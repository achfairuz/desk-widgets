import json
import os
import subprocess
import sys
import time
import unittest

from helpers import DESKCTL, DataDirTest, ServerTest

from deskwidgets import agents, backends

TRUST = """
╭──────────────────────────────────────────────────────────────────────────────╮
│ Accessing workspace:                                                         │
│                                                                              │
│ /Users/me/work/new-repo                                                      │
│                                                                              │
│ Quick safety check: Is this a project you created or one you trust? (Like    │
│ your own code, a well-known open source project, or work from your team).    │
│                                                                              │
│ Claude Code'll be able to read, edit, and execute files here.                │
│                                                                              │
│ ❯ 1. Yes, I trust this folder                                                │
│   2. No, exit                                                                │
╰──────────────────────────────────────────────────────────────────────────────╯
   Enter to confirm · Esc to cancel
"""

PROCEED = """
⏺ Bash(git push origin feat/x)
  ⎿  Running…
────────────────────────────────────────────────────────────────────────────────
 Bash command

   git push origin feat/x
   Push the branch

 Do you want to proceed?
 ❯ 1. Yes
   2. Yes, and don't ask again for git push commands in /Users/me/work
   3. No, and tell Claude what to do differently (esc)

 Esc to cancel · Tab to amend · ctrl+e to explain
"""

EDIT = """
────────────────────────────────────────────────────────────────────────────────
 Edit file
 src/app.ts
 Do you want to make this edit to app.ts?
 ❯ 1. Yes
   2. Yes, allow all edits during this session (shift+tab)
   3. No, and tell Claude what to do differently (esc)
"""

CHOICE = """
⏺ I need one decision before I continue.
────────────────────────────────────────────────────────────────────────────────
 ☐ Database

Which database should the service use?

❯ 1. Postgres
     Relational, what the other services use
  2. SQLite
     Single file, simplest
  3. Type something.

Enter to select · ↑/↓ to navigate · Esc to cancel
"""

EXIT_MENU = """
✻ Crunched for 35m 3s · done 2:06 PM · 1 shell still running
▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
  Background work is running
  The following will stop when you exit:

  shell · Install matching Playwright chromium and run scre…

  ❯ 1. Exit and stop tasks
    2. Move to background and exit
    3. Stay

  Enter to confirm · Esc to cancel
"""

# Newer Claude Code: dashed rule inside the box, the box header scrolled away, a countdown warning.
PROCEED_DASHED = """
 │ for r in rows: r['reason'] = reason
 │ print(len(rows))
 │ EOF
╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
 │ Claude Code can't be sure it read this command the way the shell will, so it can't rule out a dangerous removal.
 ⚠ Claude Code will automatically block this request in 1:33, to avoid holding up an unattended session
 Do you want to proceed?
 ❯ 1. Yes
   2. No
 ↑ 8 more lines
 Esc to cancel · Tab to amend
──────────────────────────────────────────────────────────────────
"""

# AskUserQuestion with 4 options: Claude Code sends a permission_prompt notification for it too.
ASK4 = """
⏺ Satu keputusan dulu sebelum lanjut.
────────────────────────────────────────────────────────────────────────────────
 ☐ Deploy

Ke lingkungan mana build ini di-deploy?

❯ 1. Staging
     Aman untuk uji
  2. Production
     Pengguna sungguhan
  3. Keduanya
     Staging dulu, lalu production
  4. Type something.
────────────────────────────────────────────────────────────────────────────────
  5. Chat about this

Enter to select · ↑/↓ to navigate · Esc to cancel
"""

# The same pane after the question was answered: a numbered list in the reply is not a dialog.
ANSWERED = """
⏺ Sudah: Staging dipilih, deploy berjalan.
  1. build selesai
  2. upload selesai

────────────────────────────────────────────────────────────────────────────────
> 
────────────────────────────────────────────────────────────────────────────────
  ? for shortcuts
"""

UNKNOWN = """
⏺ Working on it
  Some free text that no parser knows
  > waiting
"""


class ParseDialogTest(unittest.TestCase):
    """agents.parse_dialog: the answerable PM popup (same rules as Swift PMDialogParser)."""

    def test_ask_user_question_four_options(self):
        d = agents.parse_dialog(ASK4)
        self.assertEqual((d["kind"], d["title"], d["question"]), ("question", "Deploy", "Ke lingkungan mana build ini di-deploy?"))
        self.assertEqual([o["label"] for o in d["options"]], ["Staging", "Production", "Keduanya", "Type something."])
        self.assertEqual([o["isOther"] for o in d["options"]], [False, False, False, True])
        self.assertEqual(d["options"][0]["detail"], "Aman untuk uji")
        self.assertEqual((d["cursor"], d["multiSelect"]), (1, False))

    def test_permission(self):
        d = agents.parse_dialog(PROCEED)
        self.assertEqual((d["kind"], d["title"], d["question"]), ("permission", "Bash command", "Do you want to proceed?"))
        self.assertEqual(d["body"], ["git push origin feat/x", "Push the branch"])
        self.assertEqual(len(d["options"]), 3)
        self.assertEqual(agents.parse_dialog(PROCEED_DASHED)["kind"], "permission")

    def test_other_menus_and_multi_select(self):
        self.assertEqual(agents.parse_dialog(CHOICE)["question"], "Which database should the service use?")
        self.assertEqual(agents.parse_dialog(EXIT_MENU)["kind"], "question")
        multi = agents.parse_dialog(ASK4.replace("1. Staging", "1. [ ] Staging").replace("2. Production", "2. [ ] Production"))
        self.assertTrue(multi["multiSelect"])
        self.assertEqual(multi["options"][0]["label"], "Staging")
        self.assertEqual(agents.parse_dialog(ASK4.replace("❯ 1.", "  1.").replace("  3. Keduanya", "❯ 3. Keduanya"))["cursor"], 3)

    def test_no_dialog(self):
        for s in (ANSWERED, UNKNOWN, "", None):
            self.assertIsNone(agents.parse_dialog(s))


class ClassifyTest(unittest.TestCase):
    def test_trust_folder(self):
        d = agents.classify(TRUST)
        self.assertEqual(d["kind"], "trust")
        self.assertEqual(d["snippet"], ["Quick safety check: Is this a project you created or one you trust?",
                                        "/Users/me/work/new-repo"])
        self.assertIn("Yes, I trust this folder", d["options"])

    def test_old_trust_wording(self):
        d = agents.classify("Do you trust the files in this folder?\n\n/tmp/x\n\n❯ 1. Yes, proceed\n  2. No, exit\n"
                            "Enter to confirm · Esc to exit")
        self.assertEqual(d["kind"], "trust")

    def test_proceed_permission(self):
        d = agents.classify(PROCEED)
        self.assertEqual(d["kind"], "permission")
        self.assertEqual(d["title"], "Bash command")
        self.assertEqual(d["snippet"], ["Bash command: git push origin feat/x", "Do you want to proceed?"])
        self.assertEqual(len(d["options"]), 3)

    def test_dashed_permission_with_countdown(self):
        d = agents.classify(PROCEED_DASHED)
        self.assertEqual(d["kind"], "permission")
        self.assertEqual(d["title"], "Permission")
        self.assertTrue(d["snippet"][0].startswith("Claude Code can't be sure it read this command"), d["snippet"])
        self.assertEqual(d["snippet"][1], "Do you want to proceed?")
        self.assertNotIn("1:33", " ".join(d["snippet"]))  # stable while the countdown runs (no re-render / rewrite)

    def test_edit_permission_without_footer(self):
        d = agents.classify(EDIT)
        self.assertEqual(d["kind"], "permission")
        self.assertIn("Do you want to make this edit to app.ts?", d["snippet"])

    def test_choice(self):
        d = agents.classify(CHOICE)
        self.assertEqual(d["kind"], "choice")
        self.assertEqual(d["snippet"][0], "Which database should the service use?")
        self.assertTrue(d["snippet"][1].startswith("Postgres / SQLite"))

    def test_exit_menu_is_a_choice(self):
        d = agents.classify(EXIT_MENU)
        self.assertEqual(d["kind"], "choice")
        self.assertEqual(d["title"], "Background work is running")

    def test_ansi_and_unknown(self):
        self.assertEqual(agents.classify("\x1b[1m" + PROCEED.replace("\n", "\x1b[0m\n"))["kind"], "permission")
        d = agents.classify(UNKNOWN)
        self.assertEqual(d["kind"], "other")
        self.assertEqual(d["snippet"], ["Some free text that no parser knows", "> waiting"])
        self.assertEqual(agents.classify("")["kind"], "other")

    def test_old_dialog_text_above_the_last_rule_is_ignored(self):
        screen = PROCEED + "\n⏺ Done, pushed.\n────────────────────────────────\n❯ \n────────────────────────────────\n"
        self.assertEqual(agents.classify(screen)["kind"], "other")


def pane(pid, status="blocked", ws="w2", tab="w2:t1"):
    return {"pane_id": pid, "agent": "claude", "agent_status": status, "workspace_id": ws, "tab_id": tab,
            "cwd": "/work/" + pid}


class FakeHerdr(object):
    """Answers the read-only herdr commands from a dict; records every call."""

    def __init__(self):
        self.panes = []
        self.screens = {}
        self.calls = []

    def __call__(self, cmd, timeout=20):
        a = cmd.args
        self.calls.append(a)
        if a[:2] == ["pane", "list"]:
            return 0, json.dumps({"result": {"panes": self.panes}}), ""
        if a[:2] == ["agent", "list"]:
            return 0, json.dumps({"result": {"agents": [dict(p, name="prog-" + p["pane_id"][-1]) for p in self.panes]}}), ""
        if a[:2] == ["workspace", "list"]:
            return 0, json.dumps({"result": {"workspaces": [{"workspace_id": "w2", "label": "stack"}]}}), ""
        if a[:2] == ["tab", "list"]:
            return 0, json.dumps({"result": {"tabs": [{"tab_id": "w2:t1", "label": "prog-1"}]}}), ""
        if a[:2] == ["pane", "read"]:
            return 0, self.screens.get(a[2], ""), ""
        return 1, "", "unexpected command %r" % a


class StateTest(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"}})
        self.h = FakeHerdr()

    def scan(self):
        return agents.scan_once(runner=self.h)

    def test_read_only_commands(self):
        self.h.panes = [pane("w2:p1"), pane("w2:p2", "working")]
        self.h.screens = {"w2:p1": PROCEED}
        self.scan()
        for a in self.h.calls:
            self.assertIn(a[:2], (["pane", "list"], ["agent", "list"], ["workspace", "list"], ["tab", "list"],
                                  ["pane", "read"]))
        self.assertEqual([a for a in self.h.calls if a[:2] == ["pane", "read"]],
                         [["pane", "read", "w2:p1", "--source", "visible"]])

    def test_dedup_and_auto_clear(self):
        self.h.panes = [pane("w2:p1")]
        self.h.screens = {"w2:p1": PROCEED}
        r1 = self.scan()
        self.assertEqual(len(r1["fresh"]), 1)
        a = r1["state"]["alerts"][0]
        self.assertEqual((a["agent"], a["workspace"], a["tab"], a["kind"]), ("prog-1", "stack", "prog-1", "permission"))
        # Still blocked on the same dialog: same alert, no new notification.
        r2 = self.scan()
        self.assertEqual(r2["fresh"], [])
        self.assertEqual(r2["state"]["alerts"][0]["id"], a["id"])
        # Dismissed: stays dismissed while the same dialog waits.
        agents.dismiss(a["id"])
        r3 = self.scan()
        self.assertTrue(r3["state"]["alerts"][0]["dismissed"])
        self.assertEqual(r3["fresh"], [])
        # Another kind of dialog in the same pane: a new popup.
        self.h.screens = {"w2:p1": TRUST}
        r4 = self.scan()
        self.assertEqual(len(r4["fresh"]), 1)
        self.assertEqual(r4["state"]["alerts"][0]["kind"], "trust")
        self.assertFalse(r4["state"]["alerts"][0]["dismissed"])
        # Answered in the terminal: the alert disappears by itself.
        self.h.panes = [pane("w2:p1", "working")]
        r5 = self.scan()
        self.assertEqual(r5["state"]["alerts"], [])
        self.assertEqual(self.read_json("agent-attention.json")["alerts"], [])

    def test_kinds_filter_and_disable(self):
        self.h.panes = [pane("w2:p1"), pane("w2:p2")]
        self.h.screens = {"w2:p1": PROCEED, "w2:p2": CHOICE}
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"},
                                        "agents": {"kinds": ["choice"]}})
        st = self.scan()["state"]
        self.assertEqual([a["kind"] for a in st["alerts"]], ["choice"])
        self.write_json("config.json", {"version": 2, "agents": {"enabled": False}})
        st = self.scan()["state"]
        self.assertEqual(st["alerts"], [])
        self.assertEqual(st["source"], "off")
        self.assertEqual(self.h.calls[-1][:2], ["pane", "read"])  # nothing new was called while off

    def test_herdr_error_keeps_alerts(self):
        self.h.panes = [pane("w2:p1")]
        self.h.screens = {"w2:p1": PROCEED}
        self.scan()

        def broken(cmd, timeout=20):
            return 1, "", '{"error":{"code":"socket","message":"server not running"}}'
        st = agents.scan_once(runner=broken)["state"]
        self.assertEqual(len(st["alerts"]), 1)
        self.assertIn("server not running", st["problem"])

    def test_unsupported_backend(self):
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "tmux", "target": "pm:0.0"},
                                        "agents": {"source": "tmux"}})
        st = agents.scan_once()["state"]
        self.assertEqual(st["alerts"], [])
        self.assertIn("tmux", st["problem"])

    def test_settings_defaults(self):
        s = agents.settings({})
        self.assertEqual((s["enabled"], s["interval"], s["kinds"], s["notify"]), (True, 5, ["trust", "permission"], True))
        s = agents.settings({"agents": {"interval": 0.1, "kinds": ["trust", "bogus"], "notify": False}})
        self.assertEqual((s["interval"], s["kinds"], s["notify"]), (agents.MIN_INTERVAL, ["trust"], False))

    def test_notifications_once(self):
        got = []
        backends.add_notify_listener(lambda t, b: got.append((t, b)))
        try:
            self.h.panes = [pane("w2:p1")]
            self.h.screens = {"w2:p1": TRUST}
            self.scan()
            self.scan()
        finally:
            backends._listeners.clear()
        self.assertEqual(len(got), 1)
        self.assertIn("trust", got[0][0])
        self.assertIn("prog-1", got[0][1])

    def test_choice_and_other_are_opt_in(self):
        self.h.panes = [pane("w2:p1"), pane("w2:p2"), pane("w2:p3")]
        self.h.screens = {"w2:p1": EXIT_MENU, "w2:p2": UNKNOWN, "w2:p3": PROCEED}
        self.assertEqual([a["kind"] for a in self.scan()["state"]["alerts"]], ["permission"])
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"},
                                        "agents": {"kinds": list(agents.KINDS)}})
        self.assertEqual(sorted(a["kind"] for a in self.scan()["state"]["alerts"]), ["choice", "other", "permission"])

    def test_open_is_focus_only(self):
        self.h.panes = [pane("w2:p1")]
        self.h.screens = {"w2:p1": PROCEED}
        a = self.scan()["state"]["alerts"][0]
        _, err, line = agents.open_pane(a["id"])  # dry run: logged, not executed
        self.assertIsNone(err)
        self.assertTrue(line.endswith("agent focus w2:p1"), line)


class CliTest(DataDirTest):
    def run_cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ), timeout=30)
        return p.returncode, p.stdout.decode(), p.stderr.decode()

    def test_agents_list_and_dismiss(self):
        self.write_json("agent-attention.json", {"version": 1, "source": "herdr", "alerts": [
            {"id": "abc123", "key": "w2:p1|trust", "pane": "w2:p1", "agent": "prog-1", "workspace": "stack",
             "tab": "prog-1", "kind": "trust", "snippet": ["Is this a project you trust?"], "dismissed": False}]})
        code, out, _ = self.run_cli("agents")
        self.assertEqual(code, 0)
        self.assertIn("prog-1", out)
        self.assertIn("Is this a project you trust?", out)
        code, out, _ = self.run_cli("agents", "--json")
        self.assertEqual(json.loads(out)["alerts"][0]["openCommand"], "herdr agent focus w2:p1")
        code, out, _ = self.run_cli("agents", "dismiss", "w2:p1")
        self.assertEqual(code, 0)
        self.assertTrue(self.read_json("agent-attention.json")["alerts"][0]["dismissed"])
        code, _, err = self.run_cli("agents", "dismiss", "nope")
        self.assertEqual(code, 1)
        code, _, _ = self.run_cli("watch-agents", "--bogus")
        self.assertEqual(code, 2)


class ServerAgentsTest(ServerTest):
    def setUp(self):
        self.fake = FakeHerdr()
        self.fake.panes = [pane("w2:p1")]
        self.fake.screens = {"w2:p1": PROCEED}
        DataDirTest.setUp(self)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"},
                                        "agents": {"interval": 2}})
        from deskwidgets import server
        import threading
        self.server_mod = server
        self.srv, self.hub = server.make_server("127.0.0.1", 0, token="test-token-123", interval=0.1,
                                                agent_runner=self.fake)
        self.port = self.srv.server_address[1]
        self.hub.start()
        self.thread = threading.Thread(target=self.srv.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.thread.start()

    def wait_alerts(self, n):
        for _ in range(60):
            st, obj, _ = self.request("GET", "/api/agents")
            if len(obj["alerts"]) == n:
                return obj
            time.sleep(0.1)
        self.fail("alerts never became %d" % n)

    def test_agents_api(self):
        obj = self.wait_alerts(1)
        a = obj["alerts"][0]
        self.assertEqual(a["kind"], "permission")
        st, state, _ = self.request("GET", "/api/state")
        self.assertEqual(state["agents"]["alerts"][0]["id"], a["id"])
        st, r, _ = self.request("POST", "/api/agents/%s/open" % a["id"], {})
        self.assertEqual(st, 200)
        self.assertIn("agent focus w2:p1", r["command"])
        st, r, _ = self.request("POST", "/api/agents/%s/dismiss" % a["id"], {})
        self.assertEqual(st, 200)
        self.assertTrue(r["agents"]["alerts"][0]["dismissed"])
        st, _, _ = self.request("POST", "/api/agents/nope/dismiss", {})
        self.assertEqual(st, 400)
        st, _, _ = self.request("POST", "/api/agents/%s/dismiss" % a["id"], {}, token=False)
        self.assertEqual(st, 401)


if __name__ == "__main__":
    unittest.main()
