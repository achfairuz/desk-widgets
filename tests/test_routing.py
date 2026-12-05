"""Reply routing: origin pane recorded by hook/notify/reply/audit, the active PM session, fallbacks, follow=fixed."""

import json
import os

from helpers import DataDirTest, ServerTest
from deskwidgets import backends, core


class FakeHerdr(object):
    """Stands in for `herdr pane list / tab list / workspace list / pane get` (core.herdr_json)."""

    def __init__(self, panes):
        self.panes = dict(panes)            # pane_id -> (tab_id, tab label)
        self.calls = []

    def __call__(self, args, c=None):
        self.calls.append(list(args))
        if args[:2] == ["pane", "list"]:
            return {"panes": [{"pane_id": p, "tab_id": t} for p, (t, _) in self.panes.items()]}, None
        if args[:2] == ["tab", "list"]:
            return {"tabs": [{"tab_id": t, "label": l, "workspace_id": t.split(":")[0]}
                             for _, (t, l) in self.panes.items()]}, None
        if args[:2] == ["workspace", "list"]:
            return {"workspaces": [{"workspace_id": "w1", "label": "pm"}]}, None
        if args[:2] == ["pane", "get"]:
            return ({"pane": {"pane_id": args[2]}}, None) if args[2] in self.panes else (None, "pane_not_found")
        return None, None


def herdr_env(pane, tab="w1:t1"):
    return {"DESKWIDGETS_ROLE": "pm", "HERDR_PANE_ID": pane, "HERDR_TAB_ID": tab, "HERDR_WORKSPACE_ID": "w1"}


class RoutingTest(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p2E"}})
        self.herdr = FakeHerdr({"w1:p2E": ("w1:tA", "mobile_2"), "w1:p34": ("w1:tR", "widget"),
                                "w1:p40": ("w1:tS", "audit")})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def hook(self, event, pane, clear=False, **kw):
        h = dict({"hook_event_name": event, "cwd": "/tmp/pm", "session_id": "s-" + pane}, **kw)
        core.hook(json.dumps(h), clear=clear, env=herdr_env(pane))

    def test_origin_from_env(self):
        self.assertEqual(core.origin_from_env({"HERDR_PANE_ID": "w1:p34", "HERDR_TAB_ID": "w1:tR"}),
                         {"backend": "herdr", "pane": "w1:p34", "tabId": "w1:tR"})
        self.assertEqual(core.origin_from_env({"TMUX_PANE": "%3", "TMUX": "/tmp/t,1,0"}),
                         {"backend": "tmux", "pane": "%3"})
        self.assertIsNone(core.origin_from_env({}))

    def test_hook_records_origin_and_active_session(self):
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        ss = core.sessions_read()
        self.assertEqual([s["pane"] for s in ss], ["w1:p34"])
        self.assertEqual(ss[0]["tab"], "widget")
        self.assertEqual(ss[0]["workspace"], "pm")
        self.hook("Notification", "w1:p40", message="Claude is waiting for your input")
        self.assertEqual([s["pane"] for s in core.sessions_read()], ["w1:p40", "w1:p34"])
        ev = self.read_json("pm-hook-event.json")
        self.assertEqual((ev["pane"], ev["tab"]), ("w1:p40", "audit"))
        d = core.hook_dialog(True)
        self.assertEqual((d["pane"], d["tab"]), ("w1:p40", "audit"))
        # PostToolUse / Stop never change which session is active.
        self.hook("PostToolUse", "w1:p34", clear=True)
        self.hook("Stop", "w1:p34", clear=True)
        self.assertEqual(core.sessions_read()[0]["pane"], "w1:p40")
        # Typing in the widget tab makes it active again.
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        self.assertEqual(core.sessions_read()[0]["pane"], "w1:p34")

    def test_popups_of_two_sessions_do_not_mix(self):
        self.hook("Notification", "w1:p34", message="Claude needs your permission to use Bash")
        self.hook("Notification", "w1:p40", message="Claude is waiting for your input")
        evs = core.hook_events()
        self.assertEqual([e["pane"] for e in evs], ["w1:p34", "w1:p40"])
        d = core.hook_dialog(True)
        self.assertEqual((d["pane"], d["kind"], d["pending"]), ("w1:p40", "question", 1))
        # Stop in the widget session closes only its own popup.
        self.hook("Stop", "w1:p34", clear=True)
        self.assertEqual([e["pane"] for e in core.hook_events()], ["w1:p40"])
        # Answering the remaining popup removes the file.
        self.assertTrue(core.hook_clear(d["id"]))
        self.assertFalse(os.path.exists(core.hook_event_path()))

    def test_old_single_event_file_still_read(self):
        self.write_json("pm-hook-event.json", {"id": "abc", "at": core.now_iso(), "type": "idle_prompt",
                                               "message": "waiting", "cwd": "/tmp/pm"})
        d = core.hook_dialog(True)
        self.assertEqual((d["id"], d["pane"]), ("abc", None))
        self.assertTrue(core.hook_clear("abc"))
        self.assertFalse(os.path.exists(core.hook_event_path()))

    def test_route_origin_then_active_then_config(self):
        c = core.load_config()
        # Nothing recorded yet: terminal.target is the fallback.
        r = core.route(c)
        self.assertEqual((r["target"], r["source"]), ("w1:p2E", "config"))
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        r = core.route(c)
        self.assertEqual((r["target"], r["source"], r["tab"]), ("w1:p34", "active", "widget"))
        # A popup answer goes to the pane that asked, even if another session is active.
        r = core.route(c, origin={"backend": "herdr", "pane": "w1:p40", "tab": "audit"})
        self.assertEqual((r["target"], r["source"]), ("w1:p40", "origin"))
        # Origin pane closed: fall back to the active session and say so.
        del self.herdr.panes["w1:p40"]
        r = core.route(c, origin={"backend": "herdr", "pane": "w1:p40", "tab": "audit"})
        self.assertEqual((r["target"], r["source"]), ("w1:p34", "active"))
        self.assertIn("audit", r["note"])
        self.assertIn("widget", r["note"])
        # A session picked in the widget wins over the active one.
        self.hook("UserPromptSubmit", "w1:p2E", clear=True)
        self.assertEqual(core.route(c)["target"], "w1:p2E")
        self.assertEqual(core.route(c, pick="w1:p34")["source"], "picked")

    def test_route_skips_closed_active_session(self):
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        self.hook("UserPromptSubmit", "w1:p40", clear=True)
        del self.herdr.panes["w1:p40"]
        r = core.route(core.load_config())
        self.assertEqual((r["target"], r["source"]), ("w1:p34", "active"))
        core.sessions_prune(core.load_config())
        self.assertEqual([s["pane"] for s in core.sessions_read()], ["w1:p34"])

    def test_touch_drops_closed_panes(self):
        self.hook("UserPromptSubmit", "w1:p40", clear=True)
        del self.herdr.panes["w1:p40"]
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        self.assertEqual([s["pane"] for s in core.sessions_read()], ["w1:p34"])

    def test_follow_fixed(self):
        c = core.load_config()
        c["terminal"]["follow"] = "fixed"
        core.save_config(c)
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        r = core.route(core.load_config())
        self.assertEqual((r["target"], r["source"]), ("w1:p2E", "fixed"))
        # Answers still go to the pane that asked.
        r = core.route(core.load_config(), origin={"backend": "herdr", "pane": "w1:p40"})
        self.assertEqual(r["source"], "origin")
        # Fixed without a target behaves like active.
        c["terminal"]["target"] = ""
        core.save_config(c)
        self.assertEqual(core.route(core.load_config())["source"], "active")

    def test_notify_reply_audit_record_origin(self):
        os.environ.update(herdr_env("w1:p40", "w1:tS"))
        try:
            m = core.notify("Selesai", "PR siap").data["message"]
            self.assertEqual((m["pane"], m["paneBackend"], m["tab"]), ("w1:p40", "herdr", "audit"))
            self.assertEqual(core.sessions_read()[0]["pane"], "w1:p40")
            r = core.reply("jawaban").data["message"]
            self.assertEqual(r["pane"], "w1:p40")
            self.init_audit()
            core.audit_start("1", wait=False)
            h = self.read_json("audit.json")["items"][0]["history"][-1]
            self.assertEqual((h["pane"], h["tab"]), ("w1:p40", "audit"))
        finally:
            for k in herdr_env("x"):
                os.environ.pop(k, None)
        # Without a pane nothing is added.
        m = core.notify("Tanpa pane").data["message"]
        self.assertNotIn("pane", m)

    def test_routed_backend_targets_the_pane(self):
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        be, r = backends.routed(core.load_config())
        self.assertEqual((be.kind, be.target), ("herdr", "w1:p34"))
        be.send("halo")
        with open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8") as f:
            log = f.read()
        self.assertIn("agent prompt w1:p34 halo", log)
        self.assertNotIn("w1:p2E", log)
        # tmux origin → tmux backend on that pane.
        be, r = backends.routed(core.load_config(), origin={"backend": "tmux", "pane": "%7"})
        self.assertEqual((be.kind, be.target), ("tmux", "%7"))

    def test_dry_run_tmux_origin_ignores_local_tmux(self):
        # A machine with tmux but no tmux server (CI runners) must not turn the tmux origin into "gone".
        fake = os.path.join(self.home, "tmux")
        with open(fake, "w") as f:
            f.write("#!/bin/sh\necho 'no server running' >&2\nexit 1\n")
        os.chmod(fake, 0o755)
        c = core.load_config()
        c["terminal"]["tmuxPath"] = fake
        core.save_config(c)
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        self.assertIsNone(core.pane_alive("tmux", "%7", core.load_config()))
        r = core.route(core.load_config(), origin={"backend": "tmux", "pane": "%7"})
        self.assertEqual((r["backend"], r["target"], r["source"]), ("tmux", "%7", "origin"))

    def test_sessions_cli(self):
        import subprocess
        import sys
        from helpers import DESKCTL
        self.hook("UserPromptSubmit", "w1:p34", clear=True)
        p = subprocess.run([sys.executable, DESKCTL, "sessions", "--json"], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, env=dict(os.environ))
        self.assertEqual(p.returncode, 0, p.stderr)
        d = json.loads(p.stdout.decode())
        self.assertEqual(d["route"]["target"], "w1:p34")
        self.assertEqual(d["sessions"][0]["tab"], "widget")


class RoutingServerTest(ServerTest):
    def setUp(self):
        ServerTest.setUp(self)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p2E"}})
        self.herdr = FakeHerdr({"w1:p2E": ("w1:tA", "mobile_2"), "w1:p34": ("w1:tR", "widget"),
                                "w1:p40": ("w1:tS", "audit")})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr

    def tearDown(self):
        core.herdr_json = self._orig
        ServerTest.tearDown(self)

    def log(self):
        p = os.path.join(self.home, "prompt-dryrun.log")
        if not os.path.exists(p):
            return ""
        with open(p, encoding="utf-8") as f:
            return f.read()

    def test_prompt_goes_to_active_session_and_answer_to_origin(self):
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "a"}), clear=True,
                  env=herdr_env("w1:p34"))
        st, body, _ = self.request("GET", "/api/state")
        self.assertEqual(body["sessions"]["target"]["pane"], "w1:p34")
        self.assertEqual(body["sessions"]["sessions"][0]["tab"], "widget")
        st, body, _ = self.request("POST", "/api/prompt", {"text": "cek"})
        self.assertEqual(st, 200)
        self.assertEqual((body["route"]["target"], body["route"]["source"]), ("w1:p34", "active"))
        self.assertEqual(body["entry"]["pane"], "w1:p34")
        self.assertIn("agent prompt w1:p34", self.log())
        # Popup from another session: the answer goes to that pane.
        core.hook(json.dumps({"hook_event_name": "Notification", "message": "Claude is waiting for your input",
                              "session_id": "b"}), env=herdr_env("w1:p40"))
        st, body, _ = self.request("GET", "/api/dialog")
        d = body["dialog"]
        self.assertEqual((d["pane"], d["tab"]), ("w1:p40", "audit"))
        st, body, _ = self.request("POST", "/api/dialog/answer", {"id": d["id"], "action": "reply", "text": "ya lanjut"})
        self.assertEqual(st, 200)
        self.assertEqual(body["route"]["target"], "w1:p40")
        self.assertIn("agent prompt w1:p40 'ya lanjut'", self.log())
        self.assertNotIn("w1:p2E", self.log())

    def test_reply_in_thread_goes_to_first_prompt_pane(self):
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit"}), clear=True, env=herdr_env("w1:p34"))
        st, body, _ = self.request("POST", "/api/prompt", {"text": "awal"})
        parent = body["entry"]["id"]
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit"}), clear=True, env=herdr_env("w1:p40"))
        st, body, _ = self.request("POST", "/api/prompt", {"text": "lanjutan", "parent": parent})
        self.assertEqual((body["route"]["target"], body["route"]["source"]), ("w1:p34", "origin"))
        st, body, _ = self.request("POST", "/api/prompt", {"text": "baru"})
        self.assertEqual(body["route"]["target"], "w1:p40")
        st, body, _ = self.request("POST", "/api/prompt", {"text": "pilih", "pane": "w1:p34"})
        self.assertEqual((body["route"]["target"], body["route"]["source"]), ("w1:p34", "picked"))

    def test_web_notify_has_no_origin(self):
        os.environ.update(herdr_env("w1:p40"))
        try:
            st, body, _ = self.request("POST", "/api/messages/notify", {"title": "x"})
        finally:
            for k in herdr_env("x"):
                os.environ.pop(k, None)
        self.assertEqual(st, 200)
        self.assertNotIn("pane", core.messages_read()[-1])
