"""Reply routing: origin pane recorded by hook/notify/reply/audit, the active PM session, fallbacks, follow=fixed."""

import json
import os

from helpers import DataDirTest, ServerTest
from deskwidgets import backends, core


class FakeHerdr(object):
    """Stands in for `herdr pane list / tab list / workspace list / pane get` (core.herdr_json)."""

    def __init__(self, panes, workspaces=None, labels=None):
        self.panes = dict(panes)            # pane_id -> (tab_id, tab label)
        self.workspaces = dict(workspaces or {"w1": "pm"})
        self.labels = dict(labels or {})    # pane_id -> pane label ("stack/pm")
        self.calls = []
        self.shells = set()                 # panes without a Claude session

    def __call__(self, args, c=None):
        self.calls.append(list(args))
        if args[:2] == ["pane", "list"]:
            return {"panes": [{"pane_id": p, "tab_id": t, "workspace_id": p.split(":")[0],
                               "label": self.labels.get(p), "agent": None if p in self.shells else "claude"}
                              for p, (t, _) in self.panes.items()]}, None
        if args[:2] == ["tab", "list"]:
            return {"tabs": [{"tab_id": t, "label": l, "workspace_id": t.split(":")[0]}
                             for _, (t, l) in self.panes.items()]}, None
        if args[:2] == ["workspace", "list"]:
            return {"workspaces": [{"workspace_id": k, "label": v} for k, v in self.workspaces.items()]}, None
        if args[:2] == ["pane", "get"]:
            if args[2] not in self.panes:
                return None, "pane_not_found"
            return {"pane": {"pane_id": args[2], "agent": None if args[2] in self.shells else "claude"}}, None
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
        # idle_prompt: logged only, no popup, and the session does not become the active one.
        self.hook("Notification", "w1:p40", message="Claude is waiting for your input")
        self.assertEqual([s["pane"] for s in core.sessions_read()], ["w1:p34"])
        self.assertFalse(os.path.exists(core.hook_event_path()))
        self.hook("Notification", "w1:p40", message="Claude needs your permission to use Bash")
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
        self.hook("Notification", "w1:p40", message="Claude needs your permission to use Edit")
        evs = core.hook_events()
        self.assertEqual([e["pane"] for e in evs], ["w1:p34", "w1:p40"])
        d = core.hook_dialog(True)
        self.assertEqual((d["pane"], d["kind"], d["pending"]), ("w1:p40", "permission", 1))
        # Stop in the widget session closes only its own popup.
        self.hook("Stop", "w1:p34", clear=True)
        self.assertEqual([e["pane"] for e in core.hook_events()], ["w1:p40"])
        # Answering the remaining popup removes the file.
        self.assertTrue(core.hook_clear(d["id"]))
        self.assertFalse(os.path.exists(core.hook_event_path()))

    def test_old_single_event_file_still_read(self):
        self.write_json("pm-hook-event.json", {"id": "abc", "at": core.now_iso(), "type": "permission_prompt",
                                               "message": "needs permission", "cwd": "/tmp/pm"})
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
        core.hook(json.dumps({"hook_event_name": "Notification", "message": "Claude needs your permission to use Bash",
                              "session_id": "b"}), env=herdr_env("w1:p40"))
        from test_agents import PROCEED
        real_read = core.read_pane_screen
        core.read_pane_screen = lambda o, c=None: PROCEED if o["pane"] == "w1:p40" else None
        self.addCleanup(setattr, core, "read_pane_screen", real_read)
        st, body, _ = self.request("GET", "/api/dialog")
        d = body["dialog"]
        self.assertEqual((d["pane"], d["tab"], d["kind"]), ("w1:p40", "audit", "permission"))
        st, body, _ = self.request("POST", "/api/dialog/answer", {"id": d["id"], "action": "allow"})
        self.assertEqual(st, 200)
        self.assertEqual(body["route"]["target"], "w1:p40")
        self.assertIn("w1:p40", self.log())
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


class PMSessionRulesTest(DataDirTest):
    """Only PM sessions count: cwd exactly pm.cwd, herdr workspace in pm.workspaces (default ["pm"])."""

    def setUp(self):
        DataDirTest.setUp(self)
        self.pm = os.path.join(self.home, "pmhome")
        self.wt = os.path.join(self.pm, "tickethub", "worktree", "app", "fix")
        os.makedirs(self.wt)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"},
                                        "pm": {"cwd": self.pm}})
        self.herdr = FakeHerdr({"w1:p1": ("w1:t1", "pm-utama"), "w1:p2": ("w1:t2", "audit"),
                                "wA:p1": ("wA:t1", "prog-1"), "wA:p4": ("wA:t4", "github")},
                               workspaces={"w1": "pm", "wA": "stack"})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def hook(self, event, pane, cwd, ws=None, clear=False, **kw):
        env = {"HERDR_PANE_ID": pane, "HERDR_TAB_ID": pane.split(":")[0] + ":t1"}
        if ws is not False:
            env["HERDR_WORKSPACE_ID"] = ws or pane.split(":")[0]
        h = dict({"hook_event_name": event, "cwd": cwd, "session_id": "s-" + pane}, **kw)
        core.hook(json.dumps(h), clear=clear, env=env)

    def panes(self):
        return [s["pane"] for s in core.sessions_read()]

    def test_agent_worktree_and_other_workspace_never_count(self):
        self.hook("UserPromptSubmit", "w1:p1", self.pm, clear=True)
        self.assertEqual(self.panes(), ["w1:p1"])
        # A programmer agent in its worktree (below pm.cwd) in workspace "stack".
        self.hook("UserPromptSubmit", "wA:p1", self.wt, clear=True)
        self.hook("Notification", "wA:p1", self.wt, message="Claude needs your permission to use Bash")
        # Same cwd as the PM, but in workspace "stack": still not a PM session.
        self.hook("UserPromptSubmit", "wA:p4", self.pm, clear=True)
        self.hook("Notification", "wA:p4", self.pm, message="Claude needs your permission to use Bash")
        self.assertEqual(self.panes(), ["w1:p1"])
        self.assertFalse(os.path.exists(core.hook_event_path()))
        with open(os.path.join(self.home, "hook.log"), encoding="utf-8") as f:
            log = f.read()
        self.assertIn("bukan sesi PM: workspace stack", log)
        # DESKWIDGETS_ROLE=pm does not lift the workspace rule.
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit", "cwd": self.wt}), clear=True,
                  env={"DESKWIDGETS_ROLE": "pm", "HERDR_PANE_ID": "wA:p1", "HERDR_WORKSPACE_ID": "wA"})
        self.assertEqual(self.panes(), ["w1:p1"])

    def test_pm_workspace_session_counts_after_cd(self):
        # PM sessions cd into repos and worktrees: the workspace decides, not the cwd.
        self.hook("UserPromptSubmit", "w1:p2", self.wt, clear=True)
        self.assertEqual(self.panes(), ["w1:p2"])

    def test_unknown_workspace_needs_exact_cwd(self):
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit", "cwd": self.wt}), clear=True,
                  env={"TMUX_PANE": "%1"})
        self.assertEqual(self.panes(), [])
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit", "cwd": self.pm}), clear=True,
                  env={"TMUX_PANE": "%1"})
        self.assertEqual(self.panes(), ["%1"])

    def test_workspace_from_pane_id_and_permission_popup(self):
        self.hook("Notification", "w1:p1", self.pm, ws=False, message="Claude needs your permission to use Bash")
        self.assertEqual(self.panes(), ["w1:p1"])
        self.assertEqual(core.sessions_read()[0]["workspace"], "pm")
        d = core.hook_dialog(True)
        self.assertEqual((d["kind"], d["pane"]), ("permission", "w1:p1"))
        self.assertEqual(core.hook_events()[0]["workspace"], "pm")
        self.hook("Notification", "wA:p1", self.pm, ws=False, message="Claude needs your permission to use Bash")
        self.assertEqual([e["pane"] for e in core.hook_events()], ["w1:p1"])

    def test_workspaces_option(self):
        c = core.load_config()
        c["pm"]["workspaces"] = ["Stack"]
        core.save_config(c)
        self.hook("UserPromptSubmit", "w1:p1", self.pm, clear=True)
        self.hook("UserPromptSubmit", "wA:p4", self.pm, clear=True)
        self.assertEqual(self.panes(), ["wA:p4"])
        c["pm"]["workspaces"] = []                 # [] = any workspace
        core.save_config(c)
        self.hook("UserPromptSubmit", "w1:p1", self.pm, clear=True)
        self.assertEqual(self.panes(), ["w1:p1", "wA:p4"])

    def test_old_entries_dropped_on_read_and_touch(self):
        now = core.now_iso()
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": "wA:p1", "backend": "herdr", "at": now, "cwd": self.wt, "workspace": "stack", "tab": "prog-1"},
            {"pane": "wA:p4", "backend": "herdr", "at": now, "cwd": self.pm, "workspace": "stack", "tab": "github"},
            {"pane": "w1:p2", "backend": "herdr", "at": now, "cwd": self.wt, "tab": "audit"},
            {"pane": "w1:p9", "backend": "herdr", "at": now, "event": "notify"},
            {"pane": "w1:p1", "backend": "herdr", "at": now, "cwd": self.pm + "/", "workspace": "pm"},
            {"pane": "w1:p3", "backend": "herdr", "at": now, "cwd": self.wt, "workspace": "pm", "role": "pm"},
        ]})
        self.assertEqual(self.panes(), ["w1:p1", "w1:p3"])
        self.assertEqual(core.route(core.load_config())["target"], "w1:p1")
        self.hook("UserPromptSubmit", "w1:p1", self.pm, clear=True)
        self.assertEqual([s["pane"] for s in self.read_json("pm-sessions.json")["sessions"]], ["w1:p1"])

    def test_notify_from_agent_pane_does_not_become_active(self):
        self.hook("UserPromptSubmit", "w1:p1", self.pm, clear=True)
        old = os.getcwd()
        os.environ.update({"HERDR_PANE_ID": "wA:p1", "HERDR_WORKSPACE_ID": "wA"})
        os.chdir(self.wt)
        try:
            m = core.notify("PR dibuka", "x").data["message"]
        finally:
            os.chdir(old)
        self.assertEqual(m["pane"], "wA:p1")             # a reply still goes back to the agent that wrote it
        self.assertEqual(self.panes(), ["w1:p1"])


class TaskOwnerTest(DataDirTest):
    """A prompt about a task goes to the PM session (pane) that changed the task last."""

    def setUp(self):
        DataDirTest.setUp(self)
        self.herdr = FakeHerdr({"w1:p32": ("w1:tP", "bug"), "w1:p34": ("w1:tR", "widget"),
                                "w1:p35": ("w1:tS", "audit"), "wA:p1": ("wA:t1", "prog-1")},
                               workspaces={"w1": "pm", "wA": "stack"})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr
        self.init_audit()
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p34",
                                                                  "follow": "fixed"}})

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def run_as(self, pane, fn, *args, **env):
        env = dict({"HERDR_PANE_ID": pane, "HERDR_WORKSPACE_ID": pane.split(":")[0]} if pane else {}, **env)
        keys = ("HERDR_PANE_ID", "HERDR_TAB_ID", "HERDR_WORKSPACE_ID", "TMUX_PANE", "DESKWIDGETS_ROLE")
        old = {k: os.environ.pop(k, None) for k in keys}
        os.environ.update(env)
        try:
            return fn(*args)
        finally:
            for k, v in old.items():
                os.environ.pop(k, None)
                if v is not None:
                    os.environ[k] = v

    def item(self, iid):
        return next(i for i in self.read_json("audit.json")["items"] if str(i["id"]) == str(iid))

    def new_task(self, pane="w1:p32"):
        return self.run_as(pane, core.audit_add, "App", "Data pemesan", "Tinggi", "30").data["item"]["id"]

    def test_every_audit_command_records_the_last_session(self):
        iid = self.new_task()
        o = self.item(iid)["owner"]
        self.assertEqual((o["pane"], o["paneBackend"], o["tab"], o["workspaceId"]), ("w1:p32", "herdr", "bug", "w1"))
        steps = [("w1:p35", core.audit_start, (iid, False)), ("w1:p32", core.audit_waitpr, (iid, "", False)),
                 ("w1:p35", core.audit_review, (iid, "", False)), ("w1:p32", core.audit_revise, (iid, "x", 10, False)),
                 ("w1:p35", core.audit_hold, (iid, "", False)), ("w1:p32", core.audit_resume, (iid, False)),
                 ("w1:p35", core.audit_set, (iid, "note", "y")), ("w1:p32", core.audit_done, (iid, "", False)),
                 ("w1:p35", core.audit_cancel, (iid, "batal", False))]
        for pane, fn, args in steps:
            self.run_as(pane, fn, *args)
            self.assertEqual(self.item(iid)["owner"]["pane"], pane, fn.__name__)

    def test_agent_and_no_terminal_keep_the_owner(self):
        iid = self.new_task()
        self.run_as("wA:p1", core.audit_start, iid, False)                       # programmer agent (workspace stack)
        self.run_as("w1:p35", core.audit_set, iid, "note", "a", DESKWIDGETS_ROLE="programmer")
        self.run_as(None, core.audit_done, iid, "", False)                       # web UI / app
        self.assertEqual(self.item(iid)["owner"]["pane"], "w1:p32")
        self.assertEqual(core.item_owner("#%s" % iid)["pane"], "w1:p32")

    def test_tmux_owner(self):
        iid = self.new_task()
        self.run_as(None, core.audit_set, iid, "note", "t", TMUX_PANE="%7")
        self.assertEqual(core.item_owner(iid)["backend"], "tmux")

    def test_task_without_owner_field_uses_history(self):
        self.write_json("audit.json", {"items": [{"id": "73", "task": "x", "status": "review", "history": [
            {"kind": "mulai", "pane": "w1:p35", "tab": "audit"},
            {"kind": "review", "pane": "w1:p32", "paneBackend": "herdr", "tab": "bug"}, {"kind": "selesai"}]},
            {"id": "74", "task": "y", "status": "belum"}]})
        self.assertEqual(core.item_owner("73"), {"backend": "herdr", "pane": "w1:p32", "tab": "bug"})
        self.assertIsNone(core.item_owner("74"))
        self.assertIsNone(core.item_owner(None))
        self.assertIsNone(core.item_owner("99"))

    def test_route_owner_alive_dead_and_no_item(self):
        iid = self.new_task()
        be, r = backends.routed(item=iid)
        self.assertEqual((r["source"], r["target"], r["tab"], be.target), ("owner", "w1:p32", "bug", "w1:p32"))
        # Owner wins over the origin of a reply and over a picked session.
        r = core.route(origin={"pane": "w1:p35", "backend": "herdr"}, pick="w1:p35", owner=core.item_owner(iid))
        self.assertEqual((r["source"], r["target"]), ("owner", "w1:p32"))
        # No item: the usual rules (follow fixed).
        be, r = backends.routed()
        self.assertEqual((r["source"], be.target), ("fixed", "w1:p34"))
        # Claude left the pane (shell prompt) -> usual rules, with a note.
        self.herdr.shells.add("w1:p32")
        be, r = backends.routed(item=iid)
        self.assertEqual((r["source"], be.target), ("fixed", "w1:p34"))
        self.assertIn("bug (w1:p32)", r["note"])
        r = core.route(origin={"pane": "w1:p35", "backend": "herdr", "tab": "audit"}, owner=core.item_owner(iid))
        self.assertEqual((r["source"], r["target"]), ("origin", "w1:p35"))
        self.assertIn("pemilik", r["note"])
        # Pane closed -> same fallback.
        self.herdr.shells.clear()
        del self.herdr.panes["w1:p32"]
        be, r = backends.routed(item=iid)
        self.assertEqual((r["source"], be.target), ("fixed", "w1:p34"))


class TaskOwnerServerTest(ServerTest):
    def setUp(self):
        ServerTest.setUp(self)
        core.save_config({"version": 2, "terminal": {"backend": "herdr", "target": "w1:p34", "follow": "fixed"}})
        self._orig = core.herdr_json
        core.herdr_json = FakeHerdr({"w1:p32": ("w1:tP", "bug"), "w1:p34": ("w1:tR", "widget")})
        self.write_json("audit.json", {"items": [{"id": "73", "task": "x", "status": "review",
                                                  "owner": {"pane": "w1:p32", "paneBackend": "herdr", "tab": "bug"}}]})

    def tearDown(self):
        core.herdr_json = self._orig
        ServerTest.tearDown(self)

    def log(self):
        with open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8") as f:
            return f.read()

    def test_prompt_with_item_goes_to_owner(self):
        st, body, _ = self.request("GET", "/api/route?item=73")
        self.assertEqual((st, body["source"], body["tab"]), (200, "owner", "bug"))
        st, body, _ = self.request("GET", "/api/route")
        self.assertEqual((body["source"], body["target"]), ("fixed", "w1:p34"))
        st, body, _ = self.request("POST", "/api/prompt", {"text": "Status?", "item": "73"})
        self.assertEqual((st, body["entry"]["pane"]), (200, "w1:p32"))
        self.assertIn("agent prompt w1:p32", self.log())
        self.assertNotIn("w1:p34", self.log())


class RepoPMTest(DataDirTest):
    """The owner of a task is gone: the text goes to the PM of the task's repo (herdr "<ws>/pm", a PM session in the
    repo folder, repos[].pm); a terminal.target pane that is gone is never used."""

    REPOS = [{"owner": "o", "name": "tickethub-app", "label": "app"},
             {"owner": "o", "name": "tickethub-stack", "label": "stack"},
             {"owner": "o", "name": "tickethub-bot", "label": "bot"}]

    def setUp(self):
        DataDirTest.setUp(self)
        self.herdr = FakeHerdr({"w1:p3T": ("w1:t1C", "mobile"),
                                "wY:p1": ("wY:t1", "pm"), "wY:p2": ("wY:t2", "prog-1 · fix ← pm-stack"),
                                "wZ:p1": ("wZ:t1", "pm")},
                               workspaces={"w1": "pm", "wY": "stack", "wZ": "app"},
                               labels={"wY:p1": "stack/pm", "wY:p2": "stack/prog-1", "wZ:p1": "app/pm"})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr
        # The user's setup: follow fixed, terminal.target a pane that no longer exists.
        self.write_json("config.json", {"version": 2, "default": "app", "repos": self.REPOS,
                                        "terminal": {"backend": "herdr", "target": "w1:p34", "follow": "fixed"}})
        self.write_json("audit.json", {"items": [
            {"id": "81", "task": "Cara 1: cache Agoda 5.200 hotel (#760)", "status": "berjalan",
             "owner": {"pane": "w1:p2E", "paneBackend": "herdr", "tab": "mobile_2"}},
            {"id": "82", "task": "Fix login", "pr": "stack#901", "status": "review",
             "owner": {"pane": "w1:p2E", "paneBackend": "herdr", "tab": "mobile_2"}},
            {"id": "83", "task": "Tanpa PR", "status": "belum",
             "owner": {"pane": "w1:p2E", "paneBackend": "herdr", "tab": "mobile_2"}}]})

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def log(self):
        p = os.path.join(self.home, "prompt-dryrun.log")
        if not os.path.exists(p):
            return ""
        with open(p, encoding="utf-8") as f:
            return f.read()

    def test_task_repo_from_pr_and_text_and_string_ids(self):
        c = core.load_config()
        self.assertEqual(core.item_repo("81", c=c)["label"], "app")          # "#760" = default repo
        self.assertEqual(core.item_repo(81, c=c)["label"], "app")            # ids are strings in audit.json
        self.assertEqual(core.item_repo("#82", c=c)["label"], "stack")
        self.assertIsNone(core.item_repo("83", c=c))
        self.assertIsNone(core.item_repo("99", c=c))

    def test_owner_gone_goes_to_repo_pm(self):
        be, r = backends.routed(item="82")
        self.assertEqual((r["source"], r["target"], be.target), ("repo", "wY:p1", "wY:p1"))
        self.assertIn("mobile_2 (w1:p2E)", r["note"])
        self.assertIn("PM stack (stack/pm)", r["note"])
        # Task #81 of the bug report: "#760" -> default repo app -> app/pm.
        be, r = backends.routed(item=81)
        self.assertEqual((r["source"], be.target), ("repo", "wZ:p1"))
        err, entry, be, r = backends.send_prompt(core.load_config(), "ini hapus aja", item="81")
        self.assertIsNone(err)
        self.assertEqual((entry["status"], entry["pane"]), ("dry-run", "wZ:p1"))
        self.assertIn("agent prompt wZ:p1", self.log())
        self.assertNotIn("w1:p34", self.log())

    def test_repo_pm_without_claude_or_programmer_tab_is_skipped(self):
        self.herdr.shells.add("wY:p1")             # stack/pm is a shell; stack/prog-1 runs Claude but is no PM
        r = backends.routed(item="82")[1]
        self.assertNotEqual(r["target"], "wY:p2")
        self.assertNotEqual(r["target"], "w1:p34")

    def test_dead_target_and_no_pm_is_an_error_not_sent(self):
        self.herdr.shells.update(["wY:p1", "wZ:p1"])
        be, r = backends.routed(item="82")
        self.assertEqual((r["source"], r["target"]), ("none", ""))
        self.assertIn("tidak ada sesi PM yang hidup untuk repo stack", r["error"])
        self.assertIn("terminal.target w1:p34 sudah tidak ada", r["error"])
        err, entry, be, r = backends.send_prompt(core.load_config(), "ini hapus aja", item="82")
        self.assertIn("pilih sesi di widget", err)
        self.assertEqual(entry["status"], "gagal")
        self.assertNotIn("pane", entry)
        self.assertEqual(self.log(), "")
        # Keys (popup answers) are refused the same way.
        self.assertIn("tidak ada sesi PM", be.send_keys(["enter"]))

    def test_dead_target_uses_live_session_then_default_repo_pm(self):
        # No task: a live PM session wins over the dead pinned target (follow fixed).
        core.session_touch({"backend": "herdr", "pane": "w1:p3T"}, "UserPromptSubmit", "/x", c=core.load_config())
        r = core.route()
        self.assertEqual((r["source"], r["target"], r["tab"]), ("active", "w1:p3T", "mobile"))
        self.assertIn("w1:p34", r["note"])
        # No session either: the PM of the default repo.
        del self.herdr.panes["w1:p3T"]
        r = core.route()
        self.assertEqual((r["source"], r["target"]), ("repo", "wZ:p1"))
        self.assertIn("PM app (app/pm)", r["note"])

    def test_live_target_unchanged(self):
        c = core.load_config()
        c["terminal"]["target"] = "w1:p3T"
        core.save_config(c)
        self.assertEqual(core.route()["source"], "fixed")
        self.assertEqual(backends.routed(item="83")[1]["target"], "w1:p3T")    # no repo: usual rules

    def test_pm_tab_of_repo_workspace_is_a_pm_session(self):
        rules = core.pm_rules(core.load_config())
        self.assertTrue(core.pm_session_ok({"pane": "wY:p1", "backend": "herdr", "workspace": "stack", "tab": "pm"}, rules))
        self.assertFalse(core.pm_session_ok({"pane": "wY:p2", "backend": "herdr", "workspace": "stack",
                                             "tab": "prog-1 · fix ← pm-stack"}, rules))
        env = {"HERDR_PANE_ID": "wY:p1", "HERDR_TAB_ID": "wY:t1", "HERDR_WORKSPACE_ID": "wY"}
        core.hook(json.dumps({"hook_event_name": "Notification", "cwd": "/r/stack", "session_id": "s1",
                              "message": "Claude needs your permission to use Bash"}), env=env)
        env2 = {"HERDR_PANE_ID": "wY:p2", "HERDR_TAB_ID": "wY:t2", "HERDR_WORKSPACE_ID": "wY"}
        core.hook(json.dumps({"hook_event_name": "Notification", "cwd": "/r/stack", "session_id": "s2",
                              "message": "Claude needs your permission to use Bash"}), env=env2)
        self.assertEqual([(s["pane"], s["tab"], s["workspace"]) for s in core.sessions_read()],
                         [("wY:p1", "pm", "stack")])
        self.assertEqual([e["pane"] for e in core.hook_events()], ["wY:p1"])
        # pm.tabs [] turns the rule off.
        c = core.load_config()
        c["pm"] = {"tabs": []}
        core.save_config(c)
        self.assertEqual(core.sessions_read(), [])


class RepoPMOtherBackendsTest(DataDirTest):
    """Without herdr: repos[].pm (tmux pane) and PM sessions whose cwd is in repos[].path; backends that cannot check a
    pane (terminal, clipboard) keep terminal.target."""

    def setUp(self):
        DataDirTest.setUp(self)
        self.stack = os.path.join(self.home, "src", "tickethub-stack")
        os.makedirs(os.path.join(self.stack, "wt"))
        self._orig = core.herdr_json
        core.herdr_json = lambda args, c=None: (None, None)          # no herdr on this machine
        self.tasks()

    def tasks(self):
        self.write_json("audit.json", {"items": [
            {"id": "82", "task": "Fix login", "pr": "stack#901", "status": "review",
             "owner": {"pane": "%9", "paneBackend": "tmux", "tab": "pm:old"}}]})

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def config(self, backend, target, **stack):
        self.write_json("config.json", {"version": 2, "default": "app", "repos": [
            {"owner": "o", "name": "tickethub-app", "label": "app"},
            dict({"owner": "o", "name": "tickethub-stack", "label": "stack"}, **stack)],
            "terminal": {"backend": backend, "target": target, "follow": "fixed"}})
        return core.load_config()

    def claude_except(self, *gone):
        return lambda b, p: False if p in gone else None

    def test_tmux_repos_pm(self):
        c = self.config("tmux", "pm:0.0", pm="pm:0.1")
        r = core.route(c, owner=core.item_owner("82"), repo=core.item_repo("82", c=c),
                       claude=self.claude_except("%9"), alive=lambda b, p: None)
        self.assertEqual((r["source"], r["backend"], r["target"]), ("repo", "tmux", "pm:0.1"))
        self.assertIn("PM stack (pm:0.1)", r["note"])
        be = backends.for_route(r, c)
        self.assertEqual((be.kind, be.target), ("tmux", "pm:0.1"))

    def test_tmux_session_in_repo_path(self):
        c = self.config("tmux", "pm:0.0", path=self.stack)
        core.session_touch({"backend": "tmux", "pane": "%4"}, "UserPromptSubmit", os.path.join(self.stack, "wt"),
                           c=c, role="pm")
        core.session_touch({"backend": "tmux", "pane": "%2"}, "UserPromptSubmit", self.home, c=c, role="pm")
        r = core.route(c, owner=core.item_owner("82"), repo=core.item_repo("82", c=c),
                       claude=self.claude_except("%9"), alive=lambda b, p: None)
        self.assertEqual((r["source"], r["target"]), ("repo", "%4"))

    def test_tmux_dead_target_without_pm_is_an_error(self):
        c = self.config("tmux", "pm:0.0")
        r = core.route(c, owner=core.item_owner("82"), repo=core.item_repo("82", c=c),
                       claude=self.claude_except("%9"), alive=lambda b, p: False if p == "pm:0.0" else None)
        self.assertEqual(r["source"], "none")
        self.assertIn("repo stack", r["error"])
        self.assertIn("tidak ada sesi PM", backends.for_route(r, c).send("x"))

    def test_terminal_and_clipboard_keep_the_target(self):
        for backend in ("terminal", "clipboard"):
            self.tasks()
            c = self.config(backend, "1:2", pm="pm:0.1")
            # The owner's pane is gone; repos[].pm is a tmux pane this backend cannot address; the target cannot
            # be checked: it is still used (no false "gagal"), with a note.
            r = core.route(c, owner=core.item_owner("82"), repo=core.item_repo("82", c=c),
                           claude=self.claude_except("%9"))
            self.assertEqual((r["source"], r["target"]), ("fixed", "1:2"), backend)
            self.assertIn("pm:old (%9)", r["note"])
            self.assertNotIn("error", r)
            be = backends.for_route(r, c)
            self.assertEqual(be.kind, backend)
            if backend == "terminal":                       # clipboard needs a clipboard tool on the test machine
                self.assertIsNone(be.send("halo"), backend)
            # A task without owner, and no task at all: terminal.target as before.
            self.write_json("audit.json", {"items": [{"id": "84", "task": "x", "pr": "stack#1", "status": "belum"}]})
            be, r = backends.routed(c, item="84")
            self.assertEqual((r["source"], be.kind, be.target), ("fixed", backend, "1:2"))
            self.assertEqual(backends.routed(c)[1]["source"], "fixed")
