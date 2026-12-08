"""MCP hub: temporary HOME, fake config files per tool, and a fake `claude` CLI. The real configs are never touched."""

import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

from helpers import DESKCTL, DataDirTest

from deskwidgets import core, mcp, mcp_targets, mcp_toml

try:
    import tomllib
except ImportError:
    tomllib = None

TOKEN = "sk-SUPERSECRET-123456"

# Behaves like `claude mcp add-json|remove -s user` on $HOME/.claude.json; logs its arguments.
FAKE_CLAUDE = r'''
import json, os, sys
p = os.path.join(os.environ["HOME"], ".claude.json")
with open(os.path.join(os.environ["HOME"], "claude-calls.log"), "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\n")
d = json.load(open(p)) if os.path.exists(p) else {}
s = d.setdefault("mcpServers", {})
args = sys.argv[1:]
assert args[0] == "mcp" and args[2:4] == ["-s", "user"], args
name = args[4]
if args[1] == "add-json":
    raw = sys.stdin.read() if args[5] == "-" else args[5]
    if os.environ.get("FAKE_CLAUDE_REJECT") and os.environ["FAKE_CLAUDE_REJECT"] in raw:
        sys.exit("invalid configuration: " + raw)
    if name in s:
        sys.exit("MCP server %s already exists" % name)
    s[name] = json.loads(raw)
elif args[1] == "remove":
    if name not in s:
        sys.exit("No MCP server named " + name)
    del s[name]
json.dump(d, open(p, "w"), indent=2)
'''

CODEX_CONFIG = '''# my codex settings
model = "gpt-5"
notify = [
  "say",  # [not a table]
  "done",
]
banner = """
[mcp_servers.fake]
"""

[tui]
theme = "dark"

[mcp_servers.mine]
command = "mine-server"   # keep me

# projects below
[projects."/tmp/a b"]
trust_level = "trusted"

[[profiles]]
name = "x"
'''

USER_SERVER = {"command": "figcraft", "args": ["mcp"], "env": {}}


class McpTest(DataDirTest):
    ENV = ("HOME", "USERPROFILE", "APPDATA", "XDG_CONFIG_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR",
           "DESKWIDGETS_MCP_PATH", "FAKE_CLAUDE_REJECT")

    def setUp(self):
        DataDirTest.setUp(self)
        self._mcp_env = {k: os.environ.get(k) for k in self.ENV}
        self.user = tempfile.mkdtemp(prefix="deskwidgets-user-")
        self.bin = os.path.join(self.user, "fakebin")
        os.makedirs(self.bin)
        for k in self.ENV:
            os.environ.pop(k, None)
        os.environ["HOME"] = os.environ["USERPROFILE"] = self.user
        os.environ["APPDATA"] = os.path.join(self.user, "AppData")
        os.environ["DESKWIDGETS_MCP_PATH"] = self.bin

    def tearDown(self):
        for k, v in self._mcp_env.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.user, ignore_errors=True)
        DataDirTest.tearDown(self)

    # -- helpers -------------------------------------------------------------------------------------------

    def target(self, tid):
        return next(t for t in mcp_targets.all_targets() if t.id == tid)

    def put(self, path, content):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="") as f:
            f.write(content if isinstance(content, str) else json.dumps(content))

    def text(self, path):
        with open(path, encoding="utf-8", newline="") as f:
            return f.read()

    def fake_claude(self):
        script = os.path.join(self.bin, "fake_claude.py")
        self.put(script, FAKE_CLAUDE)
        if os.name == "nt":
            self.put(os.path.join(self.bin, "claude.cmd"), '@"%s" "%s" %%*\r\n' % (sys.executable, script))
        else:
            exe = os.path.join(self.bin, "claude")
            self.put(exe, "#!%s\n%s" % (sys.executable, FAKE_CLAUDE))
            os.chmod(exe, 0o755)

    def install_all(self):
        """Every tool present, each with a server of the user's own."""
        self.fake_claude()
        self.put(self.target("claude").path(), {"numStartups": 7, "mcpServers": {"mine": dict(USER_SERVER, type="stdio")}})
        self.put(self.target("codex").path(), CODEX_CONFIG)
        for tid in ("claude-desktop", "cursor", "gemini"):
            self.put(self.target(tid).path(), {"theme": "keep", "mcpServers": {"mine": USER_SERVER}})

    def servers(self, tid):
        return self.target(tid).read()

    def run_sync(self, **kw):
        res = {r["id"]: r for r in mcp.sync(**kw)}
        self.assertEqual([e for r in res.values() for e in r["errors"]], [])
        return res

    def ctl(self, *args, stdin=""):
        r = subprocess.run([sys.executable, DESKCTL, "mcp"] + list(args), input=stdin, capture_output=True,
                           text=True, encoding="utf-8", timeout=60)
        return r.returncode, r.stdout + r.stderr

    def add_demo(self):
        mcp.add("demo", {"command": "npx", "args": ["-y", "demo-mcp"], "env": {"DEMO_TOKEN": TOKEN, "MODE": "fast"}})

    # -- sync ----------------------------------------------------------------------------------------------

    def test_add_update_remove_every_tool_leaves_user_servers_alone(self):
        self.install_all()
        self.add_demo()
        res = self.run_sync()
        for tid, r in res.items():
            self.assertEqual(r["added"], ["demo"], tid)
            t = self.target(tid)
            self.assertEqual(t.normalize(self.servers(tid)["demo"]),
                             {"type": "stdio", "command": "npx", "args": ["-y", "demo-mcp"],
                              "env": {"DEMO_TOKEN": TOKEN, "MODE": "fast"}}, tid)
        self.assertEqual({t["id"]: t["status"] for t in mcp.status()}, dict.fromkeys(res, "tersinkron"))
        self.assertEqual(self.run_sync()["codex"]["updated"], [])

        mcp.add("demo", {"command": "uvx", "args": ["demo2"]}, replace=True)
        self.assertEqual({t["status"] for t in mcp.status()}, {"beda"})
        for tid, r in self.run_sync().items():
            self.assertEqual(r["updated"], ["demo"], tid)
            self.assertEqual(self.servers(tid)["demo"]["command"], "uvx", tid)
            self.assertNotIn(TOKEN, json.dumps(self.servers(tid)))

        mcp.set_enabled("demo", False)
        for tid, r in self.run_sync().items():
            self.assertEqual(r["removed"], ["demo"], tid)
            self.assertEqual(list(self.servers(tid)), ["mine"], tid)
        mcp.set_enabled("demo", True)
        self.run_sync()
        mcp.remove("demo")
        self.run_sync()
        for tid in res:
            self.assertEqual(list(self.servers(tid)), ["mine"], tid)
        self.assertEqual(json.loads(self.text(self.target("cursor").path()))["theme"], "keep")
        self.assertEqual(json.loads(self.text(self.target("claude").path()))["numStartups"], 7)
        self.assertEqual(self.text(self.target("codex").path()), CODEX_CONFIG)
        self.assertEqual(core.load(mcp.state_path())["files"], {})

    def test_name_conflict_is_reported_never_overwritten(self):
        self.install_all()
        before = {t.id: self.text(t.path()) for t in mcp_targets.all_targets()}
        mcp.add("mine", {"command": "other"})
        res = self.run_sync()
        for tid, r in res.items():
            self.assertEqual(r["conflicts"], ["mine"], tid)
            self.assertEqual(self.text(self.target(tid).path()), before[tid], tid)
        self.assertEqual({t["status"] for t in mcp.status()}, {"konflik"})
        mcp.remove("mine")      # removing it from the list must not remove the user's server either
        self.run_sync()
        for tid in res:
            self.assertIn("mine", self.servers(tid), tid)

    def test_identical_user_server_stays_the_users(self):
        self.put(self.target("cursor").path(), {"mcpServers": {"mine": USER_SERVER}})
        mcp.add("mine", {"command": "figcraft", "args": ["mcp"]})
        self.assertEqual(self.run_sync()["cursor"]["added"], [])
        self.assertEqual(self.servers("cursor"), {"mine": USER_SERVER})
        mcp.set_enabled("mine", False)
        self.run_sync()
        self.assertEqual(self.servers("cursor"), {"mine": USER_SERVER})

    def test_tools_not_installed_are_skipped(self):
        self.add_demo()
        res = self.run_sync()
        self.assertTrue(all(r["skipped"] for r in res.values()))
        self.assertEqual({t["status"] for t in mcp.status()}, {"tidak-terpasang"})
        self.assertEqual([n for n in os.listdir(self.user) if n != "fakebin"], [])

    def test_remote_servers_per_tool_format(self):
        self.install_all()
        mcp.add("web", {"type": "http", "url": "https://mcp.example.com/mcp", "headers": {"Authorization": TOKEN}})
        mcp.add("stream", {"type": "sse", "url": "https://mcp.example.com/sse"})
        res = self.run_sync()
        self.assertEqual(res["codex"]["unsupported"], ["stream"])
        self.assertEqual(res["claude-desktop"]["unsupported"], ["stream", "web"])
        self.assertEqual(self.servers("claude")["web"],
                         {"type": "http", "url": "https://mcp.example.com/mcp", "headers": {"Authorization": TOKEN}})
        self.assertEqual(self.servers("codex")["web"]["http_headers"], {"Authorization": TOKEN})
        self.assertEqual(self.servers("gemini")["web"]["httpUrl"], "https://mcp.example.com/mcp")
        self.assertEqual(self.servers("gemini")["stream"]["url"], "https://mcp.example.com/sse")
        self.assertEqual(self.servers("cursor")["stream"], {"url": "https://mcp.example.com/sse"})
        self.assertEqual({t["status"] for t in mcp.status()}, {"tersinkron"})

    def test_target_filter(self):
        self.install_all()
        mcp.add("one", {"command": "x"}, targets=["cursor"])
        self.run_sync()
        self.assertIn("one", self.servers("cursor"))
        self.assertNotIn("one", self.servers("codex"))
        self.assertNotIn("one", self.servers("claude"))

    def test_dry_run_writes_nothing(self):
        self.install_all()
        before = {t.id: self.text(t.path()) for t in mcp_targets.all_targets()}
        self.add_demo()
        res = self.run_sync(dry_run=True)
        self.assertEqual(res["codex"]["added"], ["demo"])
        self.assertEqual({t.id: self.text(t.path()) for t in mcp_targets.all_targets()}, before)
        self.assertFalse(os.path.exists(mcp.state_path()))

    def test_extra_keys_of_a_managed_server_survive_update(self):
        self.install_all()
        self.add_demo()
        self.run_sync()
        gem = self.target("gemini").path()
        d = json.loads(self.text(gem))
        d["mcpServers"]["demo"]["trust"] = True
        self.put(gem, d)
        cx = self.target("codex").path()
        self.put(cx, self.text(cx).replace('command = "npx"', 'command = "npx"\nstartup_timeout_sec = 30')
                 + '\n[mcp_servers.demo.tools.read]\napproval_mode = "approve"\n')
        mcp.add("demo", {"command": "uvx"}, replace=True)
        self.run_sync()
        self.assertTrue(self.servers("gemini")["demo"]["trust"])
        demo = self.servers("codex")["demo"]
        self.assertEqual((demo["command"], demo["startup_timeout_sec"]), ("uvx", 30))
        self.assertEqual(demo["tools"], {"read": {"approval_mode": "approve"}})

    def test_broken_config_is_not_touched(self):
        self.put(self.target("cursor").path(), "{ // comment\n}")
        self.put(self.target("codex").path(), 'model = "unterminated\n')
        self.add_demo()
        res = {r["id"]: r for r in mcp.sync()}
        self.assertTrue(res["cursor"]["errors"] and res["codex"]["errors"])
        self.assertEqual(self.text(self.target("cursor").path()), "{ // comment\n}")
        self.assertEqual(self.text(self.target("codex").path()), 'model = "unterminated\n')

    def test_failed_write_does_not_claim_the_name(self):
        os.makedirs(self.target("cursor").path())       # a folder where the file should be
        self.add_demo()
        res = {r["id"]: r for r in mcp.sync()}
        self.assertTrue(res["cursor"]["errors"])
        self.assertEqual(core.load_or(mcp.state_path(), {"files": {}})["files"], {})

    def test_hand_edited_list_with_wrong_shape(self):
        for server in ("text", {"command": "c", "env": ["A"]}, {"command": "c", "args": "x"}):
            self.put(mcp.list_path(), {"servers": {"x": server}})
            code, out = self.ctl("sync")
            self.assertEqual(code, 1, out)
            self.assertNotIn("Traceback", out)

    # -- claude CLI ----------------------------------------------------------------------------------------

    def test_claude_goes_through_the_cli(self):
        self.fake_claude()
        self.add_demo()
        self.run_sync()
        log = self.text(os.path.join(self.user, "claude-calls.log"))
        self.assertEqual(json.loads(log.splitlines()[0])[:5], ["mcp", "add-json", "-s", "user", "demo"])
        self.assertEqual(self.servers("claude")["demo"]["env"]["DEMO_TOKEN"], TOKEN)

    def test_claude_failure_restores_old_entry_and_hides_secret(self):
        self.fake_claude()
        self.add_demo()
        self.run_sync()
        old = self.servers("claude")["demo"]
        os.environ["FAKE_CLAUDE_REJECT"] = "uvx"
        mcp.add("demo", {"command": "uvx", "args": ["--api-key", TOKEN + "arg"],
                         "env": {"DEMO_TOKEN": TOKEN + "x"}}, replace=True)
        code, out = self.ctl("sync")
        self.assertEqual(code, 1, out)
        self.assertIn("add-json gagal", out)
        self.assertNotIn(TOKEN, out)
        self.assertEqual(self.servers("claude")["demo"], old)

    # -- secrets, backups ----------------------------------------------------------------------------------

    def test_secrets_stay_out_of_list_file_and_output(self):
        self.install_all()
        outputs = []
        code, out = self.ctl("add", "demo", "--env", "MODE=fast", "--secret", "PLAIN_NAME", "--sync", "--",
                             "npx", "demo", "--api-key", TOKEN + "arg", stdin=TOKEN + "\n")
        self.assertEqual(code, 0, out)
        outputs.append(out)
        code, out = self.ctl("add", "web", "--url", "https://u:%s@example.com/mcp?token=%s" % (TOKEN, TOKEN),
                             "--header", "Authorization=Bearer " + TOKEN)
        self.assertEqual(code, 0, out)
        outputs.append(out)
        for args in (("list",), ("list", "--json"), ("status",), ("status", "--json"), ("sync",), ("sync", "--dry-run")):
            outputs.append(self.ctl(*args)[1])
        for out in outputs:
            self.assertNotIn(TOKEN, out)
        self.assertIn("PLAIN_NAME=****", outputs[2])
        stored = self.text(mcp.list_path())
        self.assertNotIn("Bearer", stored)
        self.assertEqual(json.loads(stored)["servers"]["demo"]["env"], {"MODE": "fast", "PLAIN_NAME": {"secret": True}})
        self.assertIn(TOKEN, self.text(mcp.secrets_path()))
        if os.name != "nt":
            self.assertEqual(stat.S_IMODE(os.stat(mcp.secrets_path()).st_mode), 0o600)
        self.assertEqual(self.servers("codex")["demo"]["env"]["PLAIN_NAME"], TOKEN)

    def test_backups_made_and_trimmed(self):
        self.install_all()
        for i in range(8):
            mcp.add("demo", {"command": "c%d" % i}, replace=True)
            self.run_sync()
        for t in mcp_targets.all_targets():
            folder = core.path("mcp-backups", t.id)
            files = sorted(os.listdir(folder))
            self.assertEqual(len(files), mcp_targets.BACKUPS_KEPT, t.id)
            # The newest backup is the file as it was before the last write (still holding c6).
            self.assertIn("c6", self.text(os.path.join(folder, files[-1])), t.id)

    @unittest.skipIf(os.name == "nt", "POSIX permissions")
    def test_config_permissions_and_symlink_kept(self):
        real = os.path.join(self.user, "dotfiles", "mcp.json")
        self.put(real, {"mcpServers": {}})
        os.chmod(real, 0o640)
        os.makedirs(os.path.join(self.user, ".cursor"))
        os.symlink(real, self.target("cursor").path())
        self.add_demo()
        self.run_sync()
        self.assertTrue(os.path.islink(self.target("cursor").path()))
        self.assertEqual(stat.S_IMODE(os.stat(real).st_mode), 0o640)

    # -- import --------------------------------------------------------------------------------------------

    def test_import_then_other_tools_get_it(self):
        self.install_all()
        self.put(self.target("codex").path(), CODEX_CONFIG)
        os.remove(self.target("cursor").path())
        code, out = self.ctl("import", "claude", "--sync")
        self.assertEqual(code, 0, out)
        self.assertIn("diimpor: mine", out)
        self.assertEqual(self.servers("cursor")["mine"], {"command": "figcraft", "args": ["mcp"]})
        self.assertEqual(self.servers("codex")["mine"], {"command": "mine-server"})     # conflict: kept
        mcp.set_enabled("mine", False)
        self.run_sync()
        self.assertIn("mine", self.servers("claude"))       # imported, not managed
        self.assertNotIn("mine", self.servers("cursor"))

    def test_import_manage_takes_over(self):
        self.install_all()
        imported, _ = mcp.import_from("claude", ["mine"], manage=True)
        self.assertEqual(imported, ["mine"])
        mcp.set_enabled("mine", False)
        self.run_sync(only=["claude"])
        self.assertEqual(self.servers("claude"), {})

    def test_import_moves_credentials_to_secrets(self):
        self.put(self.target("cursor").path(),
                 {"mcpServers": {"api": {"url": "https://x.example/mcp", "headers": {"Authorization": TOKEN}}}})
        code, out = self.ctl("import", "cursor")
        self.assertEqual(code, 0, out)
        self.assertNotIn(TOKEN, out + self.text(mcp.list_path()))
        self.assertIn(TOKEN, self.text(mcp.secrets_path()))

    # -- CLI -----------------------------------------------------------------------------------------------

    def test_add_from_json_stdin(self):
        payload = {"name": "form", "type": "stdio", "commandLine": "npx -y pkg '/a dir é'",
                   "env": {"A": "1", "B": TOKEN}, "secret": ["B"]}
        code, out = self.ctl("add", "--json", "-", stdin=json.dumps(payload))
        self.assertEqual(code, 0, out)
        self.assertNotIn(TOKEN, out)
        s = mcp.load_list()["servers"]["form"]
        self.assertEqual((s["command"], s["args"]), ("npx", ["-y", "pkg", "/a dir é"]))
        code, out = self.ctl("add", "--json", "-", stdin=json.dumps(payload))
        self.assertEqual(code, 1)
        self.assertIn("sudah ada", out)

    def test_usage_errors(self):
        for args in (("add", "x"), ("add", "bad name", "--", "c"), ("add", "x", "--url", "ftp://a"),
                     ("enable", "nope"), ("import", "vim"), ("sync", "--target", "vim"), ("wat",)):
            code, out = self.ctl(*args)
            self.assertNotEqual(code, 0, args)
            self.assertNotIn("Traceback", out, args)

    def test_path_creates_list_and_broken_list_is_not_overwritten(self):
        code, out = self.ctl("path")
        self.assertEqual((code, out.strip()), (0, mcp.list_path()))
        self.put(mcp.list_path(), "{broken")
        code, out = self.ctl("add", "x", "--", "c")
        self.assertEqual(code, 1)
        self.assertEqual(self.text(mcp.list_path()), "{broken")


class TomlTest(unittest.TestCase):
    ENTRY = {"command": "c", "args": ['say "hi"', "a\\b", "é\n\x7f"], "env": {"A B": "x=y # z"}}

    def check(self, text):
        if tomllib:
            tomllib.loads(text)
        return mcp_toml.servers(text)

    def test_set_and_remove_keep_everything_else(self):
        added = mcp_toml.set_server(CODEX_CONFIG, "demo", self.ENTRY)
        self.assertTrue(added.startswith(CODEX_CONFIG))
        self.assertEqual(self.check(added)["demo"], self.ENTRY)
        self.assertEqual(sorted(self.check(added)), ["demo", "mine"])
        self.assertEqual(mcp_toml.remove_server(added, "demo"), CODEX_CONFIG)
        changed = mcp_toml.set_server(added, "demo", {"url": "https://x", "http_headers": {"K": "v"}})
        self.assertTrue(changed.startswith(CODEX_CONFIG))
        self.assertEqual(self.check(changed)["demo"], {"url": "https://x", "http_headers": {"K": "v"}})

    def test_replace_in_the_middle_and_crlf(self):
        text = CODEX_CONFIG.replace("\n", "\r\n")
        out = mcp_toml.set_server(text, "mine", {"command": "new", "args": []})
        self.assertNotIn("\n", out.replace("\r\n", ""))
        self.assertIn('# projects below\r\n[projects."/tmp/a b"]', out)
        self.assertEqual(self.check(out)["mine"], {"command": "new", "args": []})

    def test_empty_file(self):
        out = mcp_toml.set_server("", "demo", {"command": "c", "args": []})
        self.assertEqual(out, '[mcp_servers.demo]\ncommand = "c"\nargs = []\n')
        self.assertEqual(mcp_toml.remove_server(out, "demo"), "")

    def test_inline_forms_are_refused(self):
        for text in ('mcp_servers = { demo = { command = "a" } }\n', 'mcp_servers.demo.command = "a"\n',
                     '[mcp_servers]\ndemo = { command = "a" }\n'):
            self.assertIn("demo", mcp_toml.servers(text))
            self.assertRaises(mcp_toml.TomlError, mcp_toml.set_server, text, "demo", {"command": "b"})
            self.assertRaises(mcp_toml.TomlError, mcp_toml.remove_server, text, "demo")
        self.assertRaises(mcp_toml.TomlError, mcp_toml.set_server, "mcp_servers = {}\n", "x", {"command": "b"})


if __name__ == "__main__":
    unittest.main()
