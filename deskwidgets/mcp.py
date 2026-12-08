"""MCP hub: one list of MCP servers owned by DeskWidgets, copied to every AI tool installed on this computer.

Files in the data folder:
  mcp.json          the servers; a secret value is written there as {"secret": true}
  mcp-secrets.json  the secret values (mode 600)
  mcp-state.json    per config file, the server names DeskWidgets put there ("managed")

Only managed servers are ever changed or removed in a tool. A server the user configured there is left alone; when it
has the name of a DeskWidgets server and a different definition that is a conflict, never an overwrite."""

import contextlib
import json
import os
import re
import shlex
import sys
from urllib.parse import urlsplit, urlunsplit

from . import core, mcp_targets
from .mcp_targets import TargetError

NAME_RE = re.compile(r"[A-Za-z0-9_-]{1,64}")
TYPES = ("stdio", "http", "sse")
MASK = "****"
_SENSITIVE = re.compile(r"token|secret|passw|api[-_]?key|private[-_]?key|access[-_]?key|authorization|cookie|"
                        r"credential|(^|[-_])(key|pat|auth)($|[-_])", re.I)
RESTART_NOTE = ("Catatan: AI yang sedang berjalan perlu dibuka ulang untuk memuat perubahan "
                "(Claude Code: /mcp atau sesi baru).")
STATUS_LABEL = {"tersinkron": "tersinkron", "milik-anda": "sama (milik Anda, tidak dikelola)", "beda": "beda",
                "konflik": "konflik", "tidak-didukung": "tidak didukung", "tidak-terpasang": "tidak terpasang",
                "error": "error"}


# ---------------------------------------------------------------------------------------------------------
# Store


def list_path():
    return core.path("mcp.json")


def secrets_path():
    return core.path("mcp-secrets.json")


def state_path():
    return core.path("mcp-state.json")


@contextlib.contextmanager
def _locked():
    """Own lock (not core.locked): a sync calls external programs and must not stall the widgets."""
    core.ensure_dir()
    with open(core.path(".mcp.lock"), "a+") as fh:
        if core._fcntl is not None:
            core._fcntl.flock(fh.fileno(), core._fcntl.LOCK_EX)
        yield


def _load_file(p, key):
    try:
        d = core.load(p)
    except FileNotFoundError:
        return {"version": 1, key: {}}
    except (OSError, ValueError):
        raise core.DeskError("%s tidak valid; perbaiki dulu (tidak ditimpa)" % p)
    if not isinstance(d, dict) or not isinstance(d.get(key, {}), dict):
        raise core.DeskError("%s tidak valid; perbaiki dulu (tidak ditimpa)" % p)
    d.setdefault(key, {})
    return d


def load_list():
    d = _load_file(list_path(), "servers")
    shapes = (("env", dict), ("headers", dict), ("args", list), ("targets", list))
    for name, s in d["servers"].items():      # the file may be edited by hand
        if not isinstance(s, dict) or any(s.get(k) is not None and not isinstance(s[k], t) for k, t in shapes):
            raise core.DeskError("%s: bentuk server %s tidak valid; perbaiki dulu" % (list_path(), name))
    return d


def _load_secrets():
    return _load_file(secrets_path(), "servers")


def _save_secrets(d):
    # mkstemp (inside write_atomic) creates the file with mode 600; the rename keeps it.
    core.write_atomic(secrets_path(), d)
    os.chmod(secrets_path(), 0o600)


def ensure_list_file():
    if not os.path.exists(list_path()):
        core.write_atomic(list_path(), {"version": 1, "servers": {}})
    return list_path()


def _check_name(name):
    if not NAME_RE.fullmatch(name or ""):
        raise core.DeskError("nama MCP hanya huruf, angka, - dan _ (maks. 64): %r" % name)


def _field(server):
    return "env" if server.get("type", "stdio") == "stdio" else "headers"


def resolve(name, server, secrets):
    """The stored server with secret values filled in, in the shape the targets understand."""
    kind = server.get("type") or ("stdio" if server.get("command") else "http")
    if kind not in TYPES:
        raise core.DeskError("%s: type harus stdio, http atau sse" % name)
    field = "env" if kind == "stdio" else "headers"
    values = {}
    for k, v in (server.get(field) or {}).items():
        if isinstance(v, dict) and v.get("secret"):
            v = ((secrets["servers"].get(name) or {}).get(field) or {}).get(k)
            if v is None:
                raise core.DeskError("%s: rahasia %s belum diisi (tambahkan ulang dengan --replace)" % (name, k))
        values[k] = str(v)
    if kind == "stdio":
        if not server.get("command"):
            raise core.DeskError("%s: command kosong" % name)
        return {"type": kind, "command": str(server["command"]), "args": [str(a) for a in server.get("args") or []],
                "env": values}
    if not server.get("url"):
        raise core.DeskError("%s: url kosong" % name)
    return {"type": kind, "url": str(server["url"]), "headers": values}


def secret_values(data, secrets):
    """Everything to blank out in error messages: stored secrets, and arguments / URLs that carry one."""
    out = [str(v) for s in secrets["servers"].values() for group in s.values() for v in group.values()]
    for s in data["servers"].values():
        args = [str(a) for a in s.get("args") or []]
        out += [a for a, m in zip(args, mask_args(args)) if a != m]
        url = str(s.get("url") or "")
        if mask_url(url) != url:
            out.append(url)
    return [v for v in out if v]


def add(name, definition, secret_keys=(), targets=None, replace=False, enabled=True):
    """Store a server. `definition` holds plain values; names in `secret_keys`, and names that look like credentials,
    go to mcp-secrets.json. Returns the list of keys stored as secret."""
    _check_name(name)
    kind = definition.get("type") or ("stdio" if definition.get("command") else "http")
    if kind not in TYPES:
        raise core.DeskError("type harus stdio, http atau sse")
    field = "env" if kind == "stdio" else "headers"
    other = "headers" if kind == "stdio" else "env"
    if definition.get(other):
        raise core.DeskError("%s tidak dipakai untuk MCP %s" % ("header" if other == "headers" else "env", kind))
    entry = {"type": kind}
    if kind == "stdio":
        if not definition.get("command"):
            raise core.DeskError("command kosong")
        entry["command"] = str(definition["command"])
        entry["args"] = [str(a) for a in definition.get("args") or []]
    else:
        url = str(definition.get("url") or "")
        if not re.match(r"https?://\S+$", url):
            raise core.DeskError("url harus diawali http:// atau https://")
        entry["url"] = url
    values = definition.get(field) or {}
    missing = [k for k in secret_keys if k not in values]
    if missing:
        raise core.DeskError("rahasia %s tidak punya nilai" % ", ".join(missing))
    hidden = {k: str(v) for k, v in values.items() if k in secret_keys or _SENSITIVE.search(k)}
    if values:
        entry[field] = {k: ({"secret": True} if k in hidden else str(v)) for k, v in values.items()}
    entry["enabled"] = bool(enabled)
    if targets:
        entry["targets"] = list(targets)
    with _locked():
        data, secrets = load_list(), _load_secrets()
        if name in data["servers"] and not replace:
            raise core.DeskError("MCP %s sudah ada (pakai --replace untuk menimpa)" % name)
        data["servers"][name] = entry
        secrets["servers"].pop(name, None)
        if hidden:
            secrets["servers"][name] = {field: hidden}
        _save_secrets(secrets)
        core.write_atomic(list_path(), data)
    return sorted(hidden)


def remove(name):
    with _locked():
        data, secrets = load_list(), _load_secrets()
        if name not in data["servers"]:
            raise core.DeskError("MCP %s tidak ada di daftar" % name)
        del data["servers"][name]
        secrets["servers"].pop(name, None)
        core.write_atomic(list_path(), data)
        _save_secrets(secrets)


def set_enabled(name, on):
    with _locked():
        data = load_list()
        if name not in data["servers"]:
            raise core.DeskError("MCP %s tidak ada di daftar" % name)
        data["servers"][name]["enabled"] = bool(on)
        core.write_atomic(list_path(), data)


# ---------------------------------------------------------------------------------------------------------
# Sync


def _managed(state, target):
    return set(state["files"].get(target.path()) or [])


def _plan(target, data, secrets, state):
    """What a sync would do to one tool: [(name, status, action, server)], action in None|add|update|remove."""
    existing = target.read()
    managed = _managed(state, target)
    rows = []
    for name in sorted(set(data["servers"]) | managed):
        server = data["servers"].get(name)
        wanted = bool(server) and server.get("enabled", True) and (
            not server.get("targets") or target.id in server["targets"])
        old = existing.get(name)
        if wanted:
            try:
                _check_name(name)
                full = resolve(name, server, secrets)
            except core.DeskError as e:
                rows.append((name, "error", None, e.message))
                continue
            if full["type"] not in target.types:
                wanted = False
                if name not in managed:
                    rows.append((name, "tidak-didukung", None, None))
                    continue
        if not wanted:
            if name in managed:
                rows.append((name, "beda" if old is not None else "tersinkron",
                             "remove" if old is not None else "forget", None))
        elif old is None:
            rows.append((name, "beda", "add", full))
        elif name in managed:
            ok = target.same(old, full)
            rows.append((name, "tersinkron" if ok else "beda", None if ok else "update", full))
        else:
            rows.append((name, "milik-anda" if target.same(old, full) else "konflik", None, full))
    return rows


def _summary(rows):
    found = [r[1] for r in rows]
    for s in ("error", "konflik", "beda"):
        if s in found:
            return s
    return "tersinkron"


def status():
    data, secrets = load_list(), _load_secrets()
    state = _load_file(state_path(), "files")
    out = []
    for t in mcp_targets.all_targets():
        item = {"id": t.id, "label": t.label, "status": "tidak-terpasang", "servers": {}}
        if t.installed():
            item["path"] = t.path()
            try:
                rows = _plan(t, data, secrets, state)
                item["status"] = _summary(rows)
                item["servers"] = {r[0]: r[1] for r in rows if r[2] != "forget"}
            except TargetError as e:
                item["status"], item["message"] = "error", str(e)
        out.append(item)
    return out


def sync(only=None, dry_run=False):
    """Bring the installed tools in line with the list. Returns [{id, label, added, updated, removed, conflicts,
    unsupported, errors, skipped}]."""
    out = []
    verbs = {"add": "added", "update": "updated", "remove": "removed"}
    with _locked():
        data, secrets = load_list(), _load_secrets()
        state = _load_file(state_path(), "files")
        for t in mcp_targets.all_targets():
            if only and t.id not in only:
                continue
            res = {"id": t.id, "label": t.label, "added": [], "updated": [], "removed": [], "conflicts": [],
                   "unsupported": [], "errors": [], "skipped": not t.installed()}
            out.append(res)
            if res["skipped"]:
                continue
            try:
                rows = _plan(t, data, secrets, state)
                res["conflicts"] = [r[0] for r in rows if r[1] == "konflik"]
                res["unsupported"] = [r[0] for r in rows if r[1] == "tidak-didukung"]
                res["errors"] = [r[3] for r in rows if r[1] == "error"]
                changes = [(r[0], r[3] if r[2] != "remove" else None) for r in rows if r[2] in verbs]
                forget = {r[0] for r in rows if r[2] == "forget"}
                if dry_run:
                    for name, _, action, _ in rows:
                        if action in verbs:
                            res[verbs[action]].append(name)
                    continue
                managed = _managed(state, t)
                failed = {}
                if changes:
                    # Record ownership first: if the process dies half way, what was written is still ours.
                    _save_state(state, t, managed | {n for n, s in changes if s is not None})
                    try:
                        failed = t.apply(changes, secret_values(data, secrets))
                    except (TargetError, OSError):
                        _save_state(state, t, managed)      # nothing written: do not claim new names
                        raise
                for name, _, action, server in rows:
                    if action not in verbs:
                        continue
                    if name in failed:
                        res["errors"].append("%s: %s" % (name, failed[name]))
                        if action == "add":
                            managed.discard(name)
                        continue
                    res[verbs[action]].append(name)
                    if action == "remove":
                        managed.discard(name)
                    else:
                        managed.add(name)
                _save_state(state, t, managed - forget)
            except (TargetError, OSError) as e:
                res["errors"].append(str(e))
    return out


def _save_state(state, target, names):
    key = target.path()
    if names:
        state["files"][key] = sorted(names)
    else:
        state["files"].pop(key, None)
    core.write_atomic(state_path(), state)


# ---------------------------------------------------------------------------------------------------------
# Import


def import_from(target_id, names=(), manage=False):
    """Copy servers configured in a tool into the DeskWidgets list. With `manage` DeskWidgets also takes over the
    entry in that tool. Returns (imported, notes)."""
    target = next(t for t in mcp_targets.all_targets() if t.id == target_id)
    if not target.installed():
        raise core.DeskError("%s tidak terpasang" % target.label)
    try:
        existing = target.read()
    except TargetError as e:
        raise core.DeskError(str(e))
    unknown = [n for n in names if n not in existing]
    if unknown:
        raise core.DeskError("tidak ada di %s: %s" % (target.label, ", ".join(unknown)))
    imported, notes = [], []
    for name in names or sorted(existing):
        raw = existing[name]
        server = target.normalize(raw)
        if server is None or not NAME_RE.fullmatch(name):
            notes.append("%s: dilewati (nama atau format tidak didukung)" % name)
            continue
        data = load_list()
        if name in data["servers"]:
            try:
                same = target.same(raw, resolve(name, data["servers"][name], _load_secrets()))
            except core.DeskError:
                same = False
            if not same:
                notes.append("%s: dilewati, sudah ada di daftar dengan definisi lain" % name)
                continue
        else:
            try:
                add(name, server, enabled=raw.get("enabled", True) is not False)
            except core.DeskError as e:
                notes.append("%s: dilewati (%s)" % (name, e.message))
                continue
            imported.append(name)
        extra = sorted(k for k in raw if k not in mcp_targets.OWN_KEYS and k != "enabled")
        if extra:
            notes.append("%s: field khusus %s tidak ikut ke AI lain: %s" % (name, target.label, ", ".join(extra)))
        if manage:
            with _locked():
                state = _load_file(state_path(), "files")
                _save_state(state, target, _managed(state, target) | {name})
    return imported, notes


# ---------------------------------------------------------------------------------------------------------
# Output without secrets


def mask_url(url):
    try:
        u = urlsplit(url)
    except ValueError:
        return MASK
    netloc = u.netloc
    if "@" in netloc:
        netloc = MASK + "@" + netloc.rsplit("@", 1)[1]
    query = "&".join((p.split("=", 1)[0] + "=" + MASK) if "=" in p else p for p in u.query.split("&")) if u.query else ""
    return urlunsplit((u.scheme, netloc, u.path, query, u.fragment))


def mask_args(args):
    out, hide = [], False
    for a in args:
        if hide and not a.startswith("-"):
            out.append(MASK)
            hide = False
            continue
        hide = False
        key, eq, _ = a.partition("=")
        if eq and _SENSITIVE.search(key):
            a = key + "=" + MASK
        elif a.startswith("-") and _SENSITIVE.search(a.lstrip("-")):
            hide = True
        elif "://" in a:
            a = mask_url(a)
        elif re.match(r"(authorization|x-api-key|cookie)\s*:", a, re.I):
            a = a.split(":", 1)[0] + ": " + MASK
        out.append(a)
    return out


def public_list():
    """The list for display: secrets, and anything that looks like one, shown as ****."""
    out = []
    for name, s in sorted(load_list()["servers"].items()):
        kind = s.get("type") or ("stdio" if s.get("command") else "http")
        item = {"name": name, "type": kind, "enabled": s.get("enabled", True), "targets": s.get("targets") or []}
        if kind == "stdio":
            item["command"] = str(s.get("command") or "")
            item["args"] = mask_args([str(a) for a in s.get("args") or []])
        else:
            item["url"] = mask_url(str(s.get("url") or ""))
        field = "env" if kind == "stdio" else "headers"
        if s.get(field):
            item[field] = {k: (MASK if isinstance(v, dict) or _SENSITIVE.search(k) else v) for k, v in s[field].items()}
        out.append(item)
    return out


# ---------------------------------------------------------------------------------------------------------
# CLI: deskctl mcp …

CLI_USAGE = """pakai: deskctl mcp list [--json]
       deskctl mcp add <nama> [opsi] -- <command> [args…]      (stdio)
       deskctl mcp add <nama> --url <url> [--type http|sse] [opsi]
         opsi: --env K=V  --header K=V  --secret K[=V]  --target <ai,…>  --replace  --sync
       deskctl mcp add [<nama>] --json -  [--replace] [--sync]  (definisi JSON dari stdin)
       deskctl mcp remove <nama> [--sync]
       deskctl mcp enable|disable <nama> [--sync]
       deskctl mcp sync [--dry-run] [--target <ai,…>]
       deskctl mcp status [--json]
       deskctl mcp import <claude|codex|claude-desktop|cursor|gemini> [nama…] [--manage] [--sync]
       deskctl mcp path"""


def _usage(msg=None):
    raise core.DeskError("pakai: " + CLI_USAGE[7:] if not msg else "pakai: deskctl mcp: %s" % msg, 2)


def _take(args, flag):
    if flag in args:
        args.remove(flag)
        return True
    return False


def _values_of(args, flag):
    out, i = [], 0
    while i < len(args):
        if args[i] == flag or args[i].startswith(flag + "="):
            if "=" in args[i]:
                out.append(args[i].split("=", 1)[1])
                del args[i]
            elif i + 1 < len(args):
                out.append(args[i + 1])
                del args[i:i + 2]
            else:
                _usage("%s butuh nilai" % flag)
            continue
        i += 1
    return out


def _targets(values):
    out = []
    for v in ",".join(values).split(","):
        v = v.strip()
        if not v or v in ("semua", "all"):
            continue
        if v not in mcp_targets.ALIASES:
            _usage("AI tidak dikenal: %s" % v)
        out.append(mcp_targets.ALIASES[v])
    return out


def _pairs(values, flag):
    out = {}
    for v in values:
        k, eq, val = v.partition("=")
        if not eq or not k.strip():
            _usage("%s harus K=V" % flag)
        out[k.strip()] = val
    return out


def _ask_secret(key):
    if sys.stdin.isatty():
        import getpass
        return getpass.getpass("Nilai rahasia %s: " % key)
    return sys.stdin.readline().rstrip("\r\n")


def _print_sync(o, results, dry_run=False):
    words = (("added", "tambah" if dry_run else "ditambah"), ("updated", "ubah" if dry_run else "diubah"),
             ("removed", "hapus" if dry_run else "dihapus"), ("conflicts", "KONFLIK (tidak ditimpa)"),
             ("unsupported", "tidak didukung"))
    changed = failed = False
    for r in results:
        if r["skipped"]:
            o.print("%-15s: tidak terpasang, dilewati" % r["label"])
            continue
        parts = ["%s %s" % (w, ", ".join(r[k])) for k, w in words if r[k]]
        o.print("%-15s: %s" % (r["label"], "; ".join(parts) or ("ada error" if r["errors"] else "sudah sinkron")))
        for e in r["errors"]:
            o.eprint("deskctl: %s: %s" % (r["label"], e))
            failed = True
        changed = changed or bool(r["added"] or r["updated"] or r["removed"])
    if dry_run:
        o.print("(dry-run: tidak ada yang ditulis)")
    elif changed:
        o.print(RESTART_NOTE)
    return failed


def cli(o, args):
    """Handles `deskctl mcp …`; `o` is cli.IO. Returns the exit status."""
    args = list(args)
    sub = args.pop(0) if args else "list"
    command = []
    if "--" in args:
        i = args.index("--")
        args, command = args[:i], args[i + 1:]
    do_sync = _take(args, "--sync") if sub != "sync" else False
    as_json = _take(args, "--json") if sub in ("list", "status") else False

    def after_change():
        if do_sync:
            return 1 if _print_sync(o, sync()) else 0
        o.print("Belum disalin ke AI; jalankan: deskctl mcp sync")
        return 0

    if command and sub != "add":
        _usage()
    if sub == "list" and not args:
        items = public_list()
        if as_json:
            o.print(json.dumps(items, ensure_ascii=False, indent=2))
            return 0
        if not items:
            o.print("belum ada MCP (pakai: deskctl mcp add …, atau deskctl mcp import <ai>)")
        for s in items:
            what = s["url"] if "url" in s else " ".join(shlex.quote(a) for a in [s["command"]] + s["args"])
            o.print("%-20s %-8s %-5s %s" % (s["name"], "aktif" if s["enabled"] else "nonaktif", s["type"], what))
            for field, label in (("env", "env"), ("headers", "header")):
                if s.get(field):
                    o.print("%20s %s: %s" % ("", label, "  ".join("%s=%s" % kv for kv in sorted(s[field].items()))))
            if s["targets"]:
                o.print("%20s hanya: %s" % ("", ", ".join(s["targets"])))
        return 0
    if sub == "add":
        replace = _take(args, "--replace")
        source = _values_of(args, "--json")
        targets = _targets(_values_of(args, "--target"))
        if source:
            if source != ["-"] or command or len(args) > 1:
                _usage("--json - membaca definisi dari stdin")
            try:
                raw = getattr(sys.stdin, "buffer", sys.stdin).read()     # UTF-8 whatever the console code page
                d = json.loads(raw.decode("utf-8") if isinstance(raw, bytes) else raw)
                if not isinstance(d, dict):
                    raise ValueError
            except ValueError:
                raise core.DeskError("stdin bukan objek JSON")
            name = args[0] if args else str(d.get("name") or "")
            if d.get("commandLine"):
                try:
                    parts = shlex.split(str(d["commandLine"]))
                except ValueError:
                    raise core.DeskError("command: tanda kutip tidak ditutup")
                d["command"], d["args"] = (parts[0], parts[1:]) if parts else ("", [])
            secret_keys = [str(k) for k in d.get("secret") or []]
            targets = targets or _targets([str(t) for t in d.get("targets") or []])
        else:
            url = _values_of(args, "--url")
            kind = _values_of(args, "--type")
            env = _pairs(_values_of(args, "--env"), "--env")
            headers = _pairs(_values_of(args, "--header"), "--header")
            secrets = _values_of(args, "--secret")
            if len(args) != 1 or bool(url) == bool(command):
                _usage()
            name = args[0]
            d = {"type": kind[-1] if kind else ("http" if url else "stdio"), "env": env, "headers": headers}
            if url:
                d["url"] = url[-1]
            else:
                d["command"], d["args"] = command[0], command[1:]
            if (d["type"] == "stdio") != bool(command):
                _usage("--type tidak cocok dengan %s" % ("--url" if url else "command"))
            values = env if command else headers
            secret_keys = []
            for item in secrets:
                k, eq, v = item.partition("=")
                secret_keys.append(k)
                if eq:
                    values[k] = v
                elif k not in values:
                    values[k] = _ask_secret(k)
        hidden = add(name, d, secret_keys, targets, replace)
        o.print("MCP %s disimpan%s" % (name, (" (rahasia: %s)" % ", ".join(hidden)) if hidden else ""))
        return after_change()
    if sub in ("remove", "rm") and len(args) == 1:
        remove(args[0])
        o.print("MCP %s dihapus dari daftar" % args[0])
        return after_change()
    if sub in ("enable", "disable") and len(args) == 1:
        set_enabled(args[0], sub == "enable")
        o.print("MCP %s %s" % (args[0], "diaktifkan" if sub == "enable" else "dinonaktifkan"))
        return after_change()
    if sub == "sync":
        dry = _take(args, "--dry-run")
        only = _targets(_values_of(args, "--target"))
        if args:
            _usage()
        return 1 if _print_sync(o, sync(only, dry), dry) else 0
    if sub == "status" and not args:
        items = status()
        if as_json:
            o.print(json.dumps(items, ensure_ascii=False, indent=2))
            return 0
        for t in items:
            o.print("%-15s: %s%s" % (t["label"], STATUS_LABEL[t["status"]],
                                     (" - " + t["message"]) if t.get("message") else ""))
            for name, s in sorted(t["servers"].items()):
                o.print("    %-20s %s" % (name, STATUS_LABEL[s]))
        return 0
    if sub == "import":
        manage = _take(args, "--manage")
        if not args or args[0] not in mcp_targets.ALIASES:
            _usage("import <claude|codex|claude-desktop|cursor|gemini> [nama…]")
        imported, notes = import_from(mcp_targets.ALIASES[args[0]], args[1:], manage)
        o.print("diimpor: %s" % (", ".join(imported) or "(tidak ada yang baru)"))
        for n in notes:
            o.print("  " + n)
        return after_change()
    if sub == "path" and not args:
        o.print(ensure_list_file())
        return 0
    _usage()
