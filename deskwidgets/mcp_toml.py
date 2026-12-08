"""Just enough TOML to edit the `[mcp_servers.<name>]` tables of Codex's config.toml without touching anything else.

`tomllib` only exists from Python 3.11 and cannot write, so this reads the whole document (to know where every table
starts and ends, even around multi-line strings and arrays) and rewrites only the lines of one server. Every edit is
re-read and compared with the original before it is returned."""

import json
import re

ROOT_KEY = "mcp_servers"
# Keys DeskWidgets writes; any other key of a server (startup_timeout_sec, tools, …) is kept.
OWN_KEYS = ("type", "command", "args", "env", "url", "http_headers")
OWN_SUBTABLES = ("env", "http_headers")

_BARE = re.compile(r"[A-Za-z0-9_-]+")
_ESCAPES = {"b": "\b", "t": "\t", "n": "\n", "f": "\f", "r": "\r", "e": "\x1b", '"': '"', "\\": "\\"}


class TomlError(ValueError):
    pass


class Raw(str):
    """A value written back exactly as it was read (dates and other forms Python has no use for here)."""


class Section(object):
    def __init__(self, path, array, start):
        self.path = path        # table path, () for the top of the file
        self.array = array      # [[array of tables]]
        self.start = start      # offset of the header line
        self.end = start        # offset after the line of the last statement (later comments stay in place)
        self.items = []         # (key path, value)


class _Reader(object):
    def __init__(self, text):
        self.s = text
        self.i = 0

    def fail(self, what):
        raise TomlError("%s (baris %d)" % (what, self.s.count("\n", 0, self.i) + 1))

    def peek(self, n=1):
        return self.s[self.i:self.i + n]

    def take(self, token):
        if not self.s.startswith(token, self.i):
            self.fail("diharapkan %r" % token)
        self.i += len(token)

    def blanks(self):
        while self.peek() in (" ", "\t"):
            self.i += 1

    def space(self):
        """Whitespace, newlines and comments."""
        while self.i < len(self.s):
            c = self.s[self.i]
            if c in " \t\r\n":
                self.i += 1
            elif c == "#":
                j = self.s.find("\n", self.i)
                self.i = len(self.s) if j < 0 else j
            else:
                return

    def line_end(self):
        self.blanks()
        if self.peek() == "#":
            j = self.s.find("\n", self.i)
            self.i = len(self.s) if j < 0 else j
        if self.peek(2) == "\r\n":
            self.i += 2
        elif self.peek() == "\n":
            self.i += 1
        elif self.i < len(self.s):
            self.fail("teks tidak dikenal di akhir baris")

    def key_path(self):
        parts = []
        while True:
            self.blanks()
            if self.peek() in ('"', "'"):
                parts.append(self.string())
            else:
                m = _BARE.match(self.s, self.i)
                if not m:
                    self.fail("nama kunci tidak valid")
                parts.append(m.group(0))
                self.i = m.end()
            self.blanks()
            if self.peek() != ".":
                return tuple(parts)
            self.i += 1

    def string(self):
        q = self.peek()
        multi = self.peek(3) == q * 3
        self.i += 3 if multi else 1
        if multi:
            if self.peek(2) == "\r\n":
                self.i += 2
            elif self.peek() == "\n":
                self.i += 1
        out = []
        while True:
            if self.i >= len(self.s):
                self.fail("teks tidak ditutup")
            c = self.s[self.i]
            if c == q and (not multi or self.peek(3) == q * 3):
                if multi:
                    # Up to two quotes may sit right before the closing delimiter.
                    while self.s[self.i + 3:self.i + 4] == q:
                        out.append(q)
                        self.i += 1
                    self.i += 3
                else:
                    self.i += 1
                return "".join(out)
            if c == "\\" and q == '"':
                self.i += 1
                e = self.peek()
                if e in _ESCAPES:
                    out.append(_ESCAPES[e])
                    self.i += 1
                elif e in ("u", "U", "x"):
                    n = {"u": 4, "U": 8, "x": 2}[e]
                    try:
                        out.append(chr(int(self.s[self.i + 1:self.i + 1 + n], 16)))
                    except (ValueError, OverflowError):
                        self.fail("escape tidak valid")
                    self.i += 1 + n
                elif multi and e in (" ", "\t", "\r", "\n"):
                    while self.peek() in (" ", "\t", "\r", "\n"):
                        self.i += 1
                else:
                    self.fail("escape tidak valid")
                continue
            if c == "\n" and not multi:
                self.fail("teks tidak ditutup")
            out.append(c)
            self.i += 1

    def value(self):
        self.blanks()
        c = self.peek()
        if c in ('"', "'"):
            return self.string()
        if c == "[":
            self.i += 1
            out = []
            while True:
                self.space()
                if self.peek() == "]":
                    self.i += 1
                    return out
                out.append(self.value())
                self.space()
                if self.peek() == ",":
                    self.i += 1
                elif self.peek() != "]":
                    self.fail("array tidak ditutup")
        if c == "{":
            self.i += 1
            out = {}
            while True:
                self.space()
                if self.peek() == "}":
                    self.i += 1
                    return out
                k = self.key_path()
                self.take("=")
                _assign(out, k, self.value())
                self.space()
                if self.peek() == ",":
                    self.i += 1
                elif self.peek() != "}":
                    self.fail("tabel inline tidak ditutup")
        m = re.compile(r"[^,\]\}#\r\n]+").match(self.s, self.i)
        if not m or not m.group(0).strip():
            self.fail("nilai kosong")
        token = m.group(0).rstrip()
        self.i += len(token)
        if token in ("true", "false"):
            return token == "true"
        if re.fullmatch(r"[+-]?(0|[1-9](_?[0-9])*)", token):
            return int(token.replace("_", ""))
        return Raw(token)


def _assign(table, key_path, value):
    for k in key_path[:-1]:
        table = table.setdefault(k, {})
        if isinstance(table, list):
            table = table[-1]
        if not isinstance(table, dict):
            raise TomlError("kunci %s dipakai dua kali" % ".".join(key_path))
    table[key_path[-1]] = value


def parse(text):
    r = _Reader(text)
    cur = Section((), False, 0)
    sections = [cur]
    while True:
        r.space()
        if r.i >= len(text):
            return sections
        if r.peek() == "[":
            start = text.rfind("\n", 0, r.i) + 1
            array = r.peek(2) == "[["
            r.i += 2 if array else 1
            path = r.key_path()
            r.take("]]" if array else "]")
            r.line_end()
            cur = Section(path, array, start)
            cur.end = r.i
            sections.append(cur)
        else:
            key = r.key_path()
            r.take("=")
            value = r.value()
            r.line_end()
            cur.items.append((key, value))
            cur.end = r.i


def to_dict(sections):
    data = {}
    for sec in sections:
        table = data
        for i, k in enumerate(sec.path):
            last = i == len(sec.path) - 1
            if last and sec.array:
                table.setdefault(k, []).append({})
                table = table[k][-1]
                continue
            table = table.setdefault(k, {})
            if isinstance(table, list):
                table = table[-1]
            if not isinstance(table, dict):
                raise TomlError("tabel %s dipakai dua kali" % ".".join(sec.path))
        for key, value in sec.items:
            _assign(table, key, value)
    return data


def servers(text):
    """{name: settings} of every MCP server in the document, however it is written."""
    found = to_dict(parse(text)).get(ROOT_KEY, {})
    return {k: v for k, v in found.items() if isinstance(v, dict)} if isinstance(found, dict) else {}


def _string(s):
    return json.dumps(s, ensure_ascii=False).replace("\x7f", "\\u007f")


def _key(k):
    return k if _BARE.fullmatch(k) else _string(k)


def _value(v):
    if isinstance(v, Raw):
        return str(v)
    if isinstance(v, str):
        return _string(v)
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, list):
        return "[" + ", ".join(_value(x) for x in v) + "]"
    if isinstance(v, dict):
        return "{ " + ", ".join("%s = %s" % (_key(k), _value(x)) for k, x in v.items()) + " }" if v else "{}"
    raise TomlError("nilai tidak bisa ditulis")


def _block(name, entry, extras, nl):
    head = "%s.%s" % (ROOT_KEY, _key(name))
    lines = ["[%s]" % head]
    for k, v in entry.items():
        if k not in OWN_SUBTABLES:
            lines.append("%s = %s" % (_key(k), _value(v)))
    for key, v in extras:
        lines.append("%s = %s" % (".".join(_key(k) for k in key), _value(v)))
    for sub in OWN_SUBTABLES:
        if entry.get(sub):
            lines.append("")
            lines.append("[%s.%s]" % (head, sub))
            lines.extend("%s = %s" % (_key(k), _value(v)) for k, v in entry[sub].items())
    return nl.join(lines) + nl


def _check_editable(sections, name):
    """Only `[mcp_servers.<name>…]` tables can be rewritten; dotted keys and inline tables are left to the user."""
    for sec in sections:
        for key, _ in sec.items:
            full = sec.path + key
            inline_root = full == (ROOT_KEY,)
            dotted = full[:2] == (ROOT_KEY, name) and sec.path[:2] != (ROOT_KEY, name)
            if inline_root or dotted:
                raise TomlError("%s ditulis sebagai kunci inline di config.toml; ubah manual" % name)


def _without(data, name):
    d = dict(data)
    root = dict(d.get(ROOT_KEY) or {})
    root.pop(name, None)
    if root:
        d[ROOT_KEY] = root
    else:
        d.pop(ROOT_KEY, None)
    return d


def _verify(before, after_text, name, expected):
    after = to_dict(parse(after_text))
    if _without(after, name) != _without(before, name):
        raise TomlError("hasil edit mengubah bagian lain; config.toml tidak ditulis")
    got = (after.get(ROOT_KEY) or {}).get(name)
    if got != expected:
        raise TomlError("hasil edit %s tidak sesuai; config.toml tidak ditulis" % name)


def set_server(text, name, entry):
    """Document with server `name` set to `entry` (command/args/env or url/http_headers)."""
    sections = parse(text)
    _check_editable(sections, name)
    before = to_dict(sections)
    old = (before.get(ROOT_KEY) or {}).get(name) or {}
    nl = "\r\n" if "\r\n" in text else "\n"
    mine = [s for s in sections if s.path == (ROOT_KEY, name)
            or (len(s.path) == 3 and s.path[:2] == (ROOT_KEY, name) and s.path[2] in OWN_SUBTABLES)]
    extras = [(k, v) for s in mine if len(s.path) == 2 for k, v in s.items if k[0] not in OWN_KEYS]
    block = _block(name, entry, extras, nl)
    if mine:
        out, pos = [], 0
        for i, s in enumerate(mine):
            gap = text[pos:s.start]
            if i and not gap.strip():
                gap = ""
            out.append(gap)
            if i == 0:
                out.append(block)
            pos = s.end
        out.append(text[pos:])
        result = "".join(out)
    else:
        head = text
        if head and not head.endswith("\n"):
            head += nl
        if head.strip() and not head.endswith(nl + nl):
            head += nl
        result = head + block
    expected = {k: v for k, v in old.items() if k not in OWN_KEYS}
    expected.update({k: v for k, v in entry.items() if k not in OWN_SUBTABLES or v})
    _verify(before, result, name, expected)
    return result


def remove_server(text, name):
    sections = parse(text)
    _check_editable(sections, name)
    before = to_dict(sections)
    mine = [s for s in sections if s.path[:2] == (ROOT_KEY, name)]
    if not mine:
        return text
    out, pos = [], 0
    for s in mine:
        out.append(text[pos:s.start])
        pos = s.end
        while text[pos:pos + 1] in ("\n", "\r"):
            pos += 1
    out.append(text[pos:])
    result = "".join(out)
    nl = "\r\n" if "\r\n" in text else "\n"
    while result.endswith(nl + nl):
        result = result[:-len(nl)]
    _verify(before, result, name, None)
    return result
