import json
import os
import subprocess
import sys
import unittest

from helpers import DESKCTL, DataDirTest

from deskwidgets import backends, core


class DataDirPerOSTest(unittest.TestCase):
    def test_paths(self):
        # Paths use the separator of the platform asked for, not of the OS running the test.
        home = "/home/u"
        self.assertEqual(core.data_dir("darwin", {}, home), "/home/u/Library/Application Support/DeskWidgets")
        self.assertEqual(core.data_dir("linux", {}, home), "/home/u/.local/share/deskwidgets")
        self.assertEqual(core.data_dir("linux", {"XDG_DATA_HOME": "/xdg"}, home), "/xdg/deskwidgets")
        self.assertEqual(core.data_dir("win32", {"APPDATA": "C:\\Users\\u\\AppData\\Roaming"}, home),
                         "C:\\Users\\u\\AppData\\Roaming\\DeskWidgets")
        self.assertEqual(core.data_dir("win32", {}, "C:\\Users\\u"), "C:\\Users\\u\\AppData\\Roaming\\DeskWidgets")
        self.assertEqual(core.data_dir("linux", {"DESKWIDGETS_HOME": "/tmp/dw", "XDG_DATA_HOME": "/xdg"}, home), "/tmp/dw")
        self.assertEqual(core.data_dir("freebsd13", {}, home), "/home/u/.local/share/deskwidgets")

    def test_platform_monkeypatch(self):
        orig = sys.platform
        try:
            for plat, expect in (("win32", "windows"), ("linux", "linux"), ("darwin", "darwin")):
                sys.platform = plat
                self.assertEqual(core.platform_name(), expect)
        finally:
            sys.platform = orig


class PRTest(unittest.TestCase):
    C = {"version": 2, "org": "my-org", "default": "app", "repos": [
        {"owner": "my-org", "name": "my-app", "label": "app"},
        {"owner": "other-org", "name": "site", "label": "web"},
        {"owner": "third-org", "name": "my-app", "label": "app3"}]}

    def test_keys_and_links(self):
        keys = core.pr_keys("#5 web#7 https://github.com/other-org/site/pull/9 app3#1", self.C)
        # GitHub URLs first, then references in text order (same as the app).
        self.assertEqual(keys, ["site#9", "my-app#5", "site#7", "third-org/my-app#1"])
        chips = [core.pr_chip(self.C, k) for k in keys]
        self.assertEqual([c["label"] for c in chips], ["web #9", "app #5", "web #7", "app3 #1"])
        self.assertEqual([c["url"] for c in chips], [
            "https://github.com/other-org/site/pull/9", "https://github.com/my-org/my-app/pull/5",
            "https://github.com/other-org/site/pull/7", "https://github.com/third-org/my-app/pull/1"])
        self.assertEqual(core.pr_chip(self.C, "unknown#3")["url"], "https://github.com/my-org/unknown/pull/3")

    def test_normalize(self):
        self.assertEqual(core.normalize_pr("#809 web#3", self.C), "my-app#809 site#3")


class PromptTest(unittest.TestCase):
    def test_prefix(self):
        self.assertEqual(core.prompt_prefix("4", "[Widget Audit #{item}]"), "[Widget Audit #4]")
        self.assertEqual(core.prompt_prefix(None, "[Widget Audit #{item}]"), "[Widget Audit]")
        self.assertEqual(core.prompt_prefix("4", "[W]"), "[W] #4")
        self.assertEqual(core.prompt_prefix("4", ""), "#4")
        self.assertEqual(core.prompt_message("4", " hi ", ["/a.png"], "[W #{item}]"), "[W #4] hi\n[gambar] /a.png")
        self.assertEqual(core.prompt_message(None, "", ["/a.png"], ""), "\n[gambar] /a.png")


class BackendCommandTest(unittest.TestCase):
    def test_tmux(self):
        b = backends.TmuxBackend("pm:0.0", {}, plat="linux")
        cmds = b.send_commands("a 'b'\n$c")
        self.assertEqual(cmds[0].args[:3], ["load-buffer", "-b", b.buffer])
        self.assertEqual(cmds[0].stdin, "a 'b'\n$c")
        self.assertEqual(cmds[1].args, ["paste-buffer", "-p", "-d", "-b", b.buffer, "-t", "pm:0.0"])
        self.assertEqual(cmds[2].args, ["send-keys", "-t", "pm:0.0", "Enter"])
        self.assertEqual([c.args[-1] for c in b.key_commands(["up", "esc"])], ["Up", "Escape"])

    def test_tmux_on_windows_uses_wsl(self):
        b = backends.TmuxBackend("pm:0.0", {}, plat="win32")
        c = b.send_commands("x")[0]
        self.assertEqual(c.exe, "wsl")
        self.assertEqual(c.args[:2], ["tmux", "load-buffer"])
        self.assertEqual(b.read_command().argv(), ["wsl", "tmux", "capture-pane", "-p", "-J", "-t", "pm:0.0"])

    def test_clipboard(self):
        self.assertEqual(backends.clipboard_command("x", "darwin").exe, "pbcopy")
        w = backends.clipboard_command("é", "win32")
        self.assertEqual(w.exe, "clip")
        self.assertEqual(w.stdin_bytes, b"\xff\xfe" + "é".encode("utf-16-le"))

    def test_terminal_text_is_argv(self):
        b = backends.AppleTerminalBackend("", {"app": "iTerm2"})
        c = b.send_commands('say "hi"\nend tell')[0]
        self.assertEqual(c.args[0], "-")
        self.assertEqual(c.args[2], '\x1b[200~say "hi"\nend tell\x1b[201~')
        self.assertNotIn("say", c.stdin)
        self.assertTrue(b.can_send_keys)

    def test_no_shell_anywhere(self):
        root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        for n in os.listdir(os.path.join(root, "deskwidgets")):
            if n.endswith(".py"):
                src = open(os.path.join(root, "deskwidgets", n), encoding="utf-8").read()
                self.assertNotIn("shell=True", src, n)
                self.assertNotIn("os.system", src, n)


class TimerTest(DataDirTest):
    def test_state_machine(self):
        st = core.timer_command("start", "1", "Tea")
        self.assertEqual((st["state"], st["label"]), ("running", "Tea"))
        st = core.timer_command("pause")
        self.assertEqual(st["state"], "paused")
        left = st["remainingSec"]
        st = core.timer_command("start")
        self.assertEqual(st["state"], "running")
        self.assertLessEqual(st["remainingSec"], left)
        st = core.timer_command("reset")
        self.assertEqual((st["state"], st["remainingSec"], st["label"]), ("idle", 60, None))
        self.assertEqual(self.read_json("timer-command.json")["action"], "reset")


class HookScreenTest(DataDirTest):
    """permission_prompt is also sent for AskUserQuestion: the popup comes from the screen of the pane that asked."""

    def setUp(self):
        DataDirTest.setUp(self)
        from test_agents import ANSWERED, ASK4, PROCEED
        self.ask4, self.proceed, self.answered = ASK4, PROCEED, ANSWERED
        core._hook_answered.clear()
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "tmux", "target": "pm:0.0"}})
        # Session "bug-2" (another pane than the one the widget watches) asks.
        self.write_json("pm-hook-event.json", {"events": [
            {"id": "q1", "at": core.now_iso(), "type": "permission_prompt", "message": "Claude needs your permission",
             "cwd": "/tmp/pm", "pane": "%40", "paneBackend": "tmux", "tab": "bug-2"}]})

    def test_question_from_other_pane(self):
        seen = []
        d = core.hook_dialog(True, screen=lambda o: seen.append(o) or self.ask4)
        self.assertEqual(seen, [{"backend": "tmux", "pane": "%40", "tab": "bug-2"}])
        self.assertEqual((d["kind"], d["question"], d["fallback"], d["fromScreen"]),
                         ("question", "Ke lingkungan mana build ini di-deploy?", False, True))
        self.assertEqual([o["label"] for o in d["options"]], ["Staging", "Production", "Keduanya", "Type something."])
        self.assertEqual([o["id"] for o in d["options"]], ["opt-1", "opt-2", "opt-3", "opt-4"])
        self.assertEqual((d["id"], d["pane"], d["tab"], d["canReply"], d["canCancel"], d["answerInTerminal"]),
                         ("q1", "%40", "bug-2", True, True, False))

    def test_permission_from_screen(self):
        d = core.hook_dialog(True, screen=lambda o: self.proceed)
        self.assertEqual((d["kind"], d["title"], d["question"]), ("permission", "Bash command", "Do you want to proceed?"))
        self.assertEqual(len(d["options"]), 3)

    def test_answered_screen_has_no_popup(self):
        self.assertIsNone(core.hook_dialog(True, screen=lambda o: self.answered))
        self.assertEqual(len(core.hook_events()), 1)          # not answered from a popup: the event stays

    def test_unreadable_screen_is_neutral(self):
        d = core.hook_dialog(True, screen=lambda o: None)
        self.assertEqual((d["fallback"], d["options"], d["canCancel"], d["answerInTerminal"]), (True, [], False, True))
        self.assertIsNone(core.hook_dialog(True)["options"] or None)   # dry run: herdr is never run

    def test_answer_question_keys_go_to_origin_and_event_clears_when_gone(self):
        d = core.hook_dialog(True, screen=lambda o: self.ask4)
        err, r = backends.answer_dialog(d, "choose", option=3)
        self.assertIsNone(err)
        self.assertEqual(r["target"], "%40")
        log = open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8").read()
        self.assertEqual(log.count("send-keys -t %40 Down"), 2)
        self.assertIn("send-keys -t %40 Enter", log)
        self.assertNotIn("pm:0.0", log)
        self.assertEqual(len(core.hook_events()), 1)                       # still on screen: kept
        self.assertIsNotNone(core.hook_dialog(True, screen=lambda o: self.ask4))
        self.assertIsNone(core.hook_dialog(True, screen=lambda o: self.answered))
        self.assertEqual(core.hook_events(), [])                           # answered + gone: removed

    def test_reply_types_into_type_something(self):
        d = core.hook_dialog(True, screen=lambda o: self.ask4)
        err, _ = backends.answer_dialog(d, "reply", "Staging saja, besok production")
        self.assertIsNone(err)
        log = open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8").read()
        self.assertEqual(log.count("send-keys -t %40 Down"), 3)
        self.assertIn("send-keys -t %40 -l -- 'Staging saja, besok production'", log)
        self.assertIn("send-keys -t %40 Enter", log)


class HookTest(DataDirTest):
    PERM = {"hook_event_name": "Notification", "message": "Claude needs your permission to use Bash", "cwd": "/tmp/x"}
    IDLE = {"hook_event_name": "Notification", "message": "Claude is waiting for your input", "cwd": "/tmp/x"}

    def test_only_pm_session(self):
        core.hook(json.dumps(self.PERM), env={})
        self.assertFalse(os.path.exists(core.hook_event_path()))
        core.hook(json.dumps(self.PERM), env={"DESKWIDGETS_ROLE": "dev"})
        self.assertFalse(os.path.exists(core.hook_event_path()))
        core.hook(json.dumps(self.PERM), env={"DESKWIDGETS_ROLE": "pm"})
        e = self.read_json("pm-hook-event.json")
        self.assertEqual((e["type"], e["role"]), ("permission_prompt", "pm"))
        d = core.hook_dialog(True)
        self.assertEqual((d["kind"], d["canReply"]), ("permission", False))
        core.hook(json.dumps({"hook_event_name": "Stop"}), clear=True, env={"DESKWIDGETS_ROLE": "pm"})
        self.assertFalse(os.path.exists(core.hook_event_path()))

    def test_idle_and_other_notifications_never_pop_up(self):
        for h in (self.IDLE, dict(self.IDLE, notification_type="idle_prompt"),
                  dict(self.IDLE, message="x", notification_type="elicitation_dialog"),
                  dict(self.IDLE, message="Auth ok", notification_type="auth_success")):
            core.hook(json.dumps(h), env={"DESKWIDGETS_ROLE": "pm"})
            self.assertFalse(os.path.exists(core.hook_event_path()), h)
        with open(os.path.join(self.home, "hook.log"), encoding="utf-8") as f:
            log = f.read()
        self.assertIn("catat idle_prompt (tanpa popup)", log)
        self.assertIn("catat elicitation_dialog (tanpa popup)", log)
        # An idle event left in an older file is not shown either.
        self.write_json("pm-hook-event.json", {"id": "old", "at": core.now_iso(), "type": "idle_prompt",
                                               "message": "Claude is waiting for your input", "cwd": "/tmp/x"})
        self.assertIsNone(core.hook_dialog(True))

    def test_pm_cwd_must_match_exactly(self):
        pm = os.path.join(self.home, "pm")
        sub = os.path.join(pm, "sub")
        os.makedirs(sub)
        self.write_json("config.json", {"version": 2, "pm": {"cwd": [pm]}})
        core.hook(json.dumps(dict(self.PERM, cwd=sub)), env={})
        self.assertFalse(os.path.exists(core.hook_event_path()))       # a folder below pm.cwd is not the PM
        core.hook(json.dumps(dict(self.PERM, cwd=pm + "/")), env={})
        self.assertEqual(core.hook_dialog(False)["answerInTerminal"], True)

    def test_pm_cwd_as_string(self):
        # config.json written by hand: "cwd": "/Users/me" (a string, not a list) is one path, not its letters.
        pm = os.path.join(self.home, "pm")
        os.makedirs(os.path.join(pm, "worktree", "app"))
        self.write_json("config.json", {"version": 2, "pm": {"cwd": pm}})
        core.hook(json.dumps(dict(self.PERM, cwd=os.path.join(pm, "worktree", "app"))), env={})
        self.assertFalse(os.path.exists(core.hook_event_path()))
        core.hook(json.dumps(dict(self.PERM, cwd=pm)), env={})
        self.assertTrue(os.path.exists(core.hook_event_path()))


class CLITest(DataDirTest):
    def run_cli(self, *args, stdin=None):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), input=stdin, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, env=dict(os.environ))
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def test_audit_cli(self):
        self.init_audit()
        rc, out, err = self.run_cli("audit", "add", "Área", "Tâche ✓", "Tinggi", "2j")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #3 ditambahkan: Tâche ✓ (Tinggi, estimasi 120 menit)", out)
        rc, out, err = self.run_cli("audit", "start", "3")
        self.assertEqual(rc, 0, err)
        self.assertIn('timer: 120 menit, label "#3 Tâche ✓"', out)
        rc, out, err = self.run_cli("audit", "done", "3", "#4")
        self.assertIn("audit #3: selesai (PR my-app#4)", out)
        rc, out, err = self.run_cli("audit", "list")
        self.assertIn("selesai", out)
        rc, out, err = self.run_cli("audit", "start")
        self.assertEqual(rc, 2)
        self.assertIn("pakai: deskctl audit start <id>", err)
        rc, out, err = self.run_cli("audit", "start", "77")
        self.assertEqual(rc, 1)
        self.assertIn("deskctl: tugas id '77' tidak ada di audit.json", err)

    def test_audit_add_without_audit_json(self):
        # fresh install: no audit.json yet; list shows an empty board and add creates the file
        rc, out, err = self.run_cli("audit", "list")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("audit", "add", "app", "Tugas pertama", "Sedang", "30")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #1 ditambahkan: Tugas pertama", out)
        d = self.read_json("audit.json")
        self.assertEqual([i["task"] for i in d["items"]], ["Tugas pertama"])
        rc, out, err = self.run_cli("audit", "start", "9")
        self.assertEqual(rc, 1)

    def test_profiles(self):
        self.init_audit()
        c = core.load_config()
        self.assertEqual(core.profile_name(c), "developer")
        self.assertEqual(core.profile_widgets(c), core.eff(c)["widgets"])
        rc, out, err = self.run_cli("config", "set", "profile.name", "Marketing")
        self.assertEqual(rc, 0, err)
        self.assertIn("profil  : marketing", out)
        self.assertIn("widgets : audit calendar schedule timer notes links kpi", out)
        rc, out, err = self.run_cli("config", "disable-widget", "kalender", "jadwal")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("config", "enable-widget", "palet")
        self.assertIn("widgets : audit timer notes links kpi palette", out)
        c = self.read_json("config.json")
        self.assertEqual(c["profile"], {"name": "marketing"})
        self.assertEqual(c["widgets"]["byProfile"], {"marketing": ["audit", "timer", "notes", "links", "kpi", "palette"]})
        self.assertNotIn("enabled", c["widgets"])      # the developer list is not touched
        # PM/AI widgets cannot be switched on outside the developer profile
        rc, out, err = self.run_cli("config", "enable-widget", "prompt")
        self.assertEqual(rc, 1)
        self.assertIn("widget tidak dikenal di profil marketing: prompt", err)
        rc, out, err = self.run_cli("config", "set", "profile.name", "akuntan")
        self.assertEqual(rc, 1)
        self.assertIn("profil tidak dikenal: akuntan", err)
        # design has its own defaults; developer comes back unchanged
        rc, out, err = self.run_cli("config", "set", "profile.name", "desain")
        self.assertIn("widgets : audit timer notes palette moodboard", out)
        rc, out, err = self.run_cli("config", "set", "profile.name", "developer")
        self.assertIn("widgets : audit calendar schedule timer notes prompt pmDialog", out)
        rc, out, err = self.run_cli("config", "disable-widget", "notes")
        self.assertEqual(self.read_json("config.json")["widgets"]["enabled"],
                         ["audit", "calendar", "schedule", "timer", "prompt", "pmDialog", "herdr"])
        self.assertEqual(self.read_json("config.json")["widgets"]["byProfile"]["marketing"][-1], "palette")
        # the audit commands keep working in every profile
        self.run_cli("config", "set", "profile.name", "design")
        rc, out, err = self.run_cli("audit", "add", "Brand", "Logo baru", "Sedang", "30")
        self.assertEqual(rc, 0, err)

    def test_links_kpi_palette_cli(self):
        rc, out, err = self.run_cli("links")
        self.assertEqual(rc, 0, err)
        self.assertIn("belum ada tautan", out)
        rc, out, err = self.run_cli("links", "add", "Meta Ads ✓", "business.facebook.com")
        self.assertEqual(rc, 0, err)
        self.assertIn("tautan #1 ditambahkan: Meta Ads ✓ -> business.facebook.com", out)
        self.run_cli("links", "add", "", "/Applications/Figma.app")
        self.assertEqual(self.read_json("links.json"), {"links": [
            {"id": "1", "title": "Meta Ads ✓", "url": "business.facebook.com"},
            {"id": "2", "title": "/Applications/Figma.app", "url": "/Applications/Figma.app"}]})
        rc, out, err = self.run_cli("links", "remove", "meta ads ✓")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("links", "add", "Brief", "~/brief.pdf")
        self.assertIn("tautan #3", out)                 # ids are not reused
        rc, out, err = self.run_cli("links", "remove", "nope")
        self.assertEqual(rc, 1)
        rc, out, err = self.run_cli("links", "add", "only-title")
        self.assertEqual(rc, 2)

        rc, out, err = self.run_cli("kpi", "add", "Leads", "1000", "640", "leads")
        self.assertEqual(rc, 0, err)
        self.assertIn("640 / 1000 leads  64%", out)
        rc, out, err = self.run_cli("kpi", "set", "leads", "+10")
        self.assertIn("650 / 1000 leads  65%", out)
        rc, out, err = self.run_cli("kpi", "target", "1", "2.5")
        self.assertEqual(self.read_json("kpi.json")["items"], [
            {"id": "1", "label": "Leads", "target": 2.5, "current": 650, "unit": "leads"}])
        rc, out, err = self.run_cli("kpi", "add", "CTR", "abc")
        self.assertEqual(rc, 1)
        self.assertIn("target harus angka", err)
        rc, out, err = self.run_cli("kpi", "remove", "Leads")
        self.assertEqual(self.read_json("kpi.json")["items"], [])

        rc, out, err = self.run_cli("palette", "new", "Brand", "#ff8fb8", "5b4")
        self.assertEqual(rc, 0, err)
        self.assertIn("palet #1 dibuat: Brand #FF8FB8 #55BB44", out)
        rc, out, err = self.run_cli("palette", "add", "brand", "#111111", "FF8FB8")
        self.assertEqual(self.read_json("palette.json")["palettes"][0]["colors"], ["#FF8FB8", "#55BB44", "#111111"])
        rc, out, err = self.run_cli("palette", "add", "1", "zz")
        self.assertEqual(rc, 1)
        self.assertIn("warna harus hex", err)
        rc, out, err = self.run_cli("palette", "new", "brand")
        self.assertEqual(rc, 1)
        rc, out, err = self.run_cli("palette", "remove", "Brand", "#5b4")
        self.assertEqual(self.read_json("palette.json")["palettes"][0]["colors"], ["#FF8FB8", "#111111"])
        rc, out, err = self.run_cli("palette", "remove", "1")
        self.assertEqual(self.read_json("palette.json")["palettes"], [])
        # hand-written files without ids are numbered like the app does
        self.write_json("kpi.json", {"items": [{"label": "A", "target": 4, "current": 1}, "junk"]})
        rc, out, err = self.run_cli("kpi", "set", "1", "4")
        self.assertIn("4 / 4  100%", out)
        self.write_json("palette.json", ["not", "an", "object"])
        rc, out, err = self.run_cli("palette")
        self.assertEqual(rc, 1)
        self.assertIn("palette.json tidak valid", err)

    def item(self, iid):
        return [i for i in self.read_json("audit.json")["items"] if i["id"] == iid][0]

    def events(self):
        return {e["key"]: e for e in self.read_json("schedule.json")["events"]}

    def test_waitpr_then_review(self):
        self.init_audit()
        self.assertEqual(self.run_cli("audit", "start", "1")[0], 0)
        rc, out, err = self.run_cli("audit", "waitpr", "1", "kode beres, tinggal buka PR")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #1: menunggu PR (kode beres, tinggal buka PR)", out)
        self.assertIn("timer: reset", out)
        it = self.item("1")
        self.assertEqual(it["status"], "menunggu-pr")
        self.assertEqual(it["history"][-1], {"at": it["history"][-1]["at"], "kind": "menunggu-pr",
                                             "note": "kode beres, tinggal buka PR"})
        self.assertEqual(self.read_json("timer-state.json")["state"], "idle")
        ev = self.events()["audit-1"]
        self.assertLessEqual(core.parse_iso(ev["end"]), core.parse_iso(core.now_iso()) + core.datetime.timedelta(minutes=1))
        rc, out, err = self.run_cli("audit", "list")
        self.assertIn("menunggu-pr", out)
        # review from menunggu-pr still works and only adds the review marker
        rc, out, err = self.run_cli("audit", "review", "1", "#9")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #1: review (PR my-app#9)", out)
        self.assertEqual(self.item("1")["status"], "review")
        self.assertIn("review-1-1", self.events())
        rc, out, err = self.run_cli("audit", "waitpr")
        self.assertEqual(rc, 2)
        self.assertIn("pakai: deskctl audit waitpr <id> [catatan]", err)

    def test_hold_resume_timer_history(self):
        self.init_audit()
        self.run_cli("audit", "start", "1")
        run_end = self.events()["audit-1"]["end"]
        rc, out, err = self.run_cli("audit", "hold", "1", "laptop berat")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #1: hold (dari berjalan): laptop berat", out)
        self.assertIn("timer: dijeda", out)
        it = self.item("1")
        self.assertEqual((it["status"], it["holdFrom"], it["holdReason"]), ("hold", "berjalan", "laptop berat"))
        self.assertEqual({k: it["history"][-1][k] for k in ("kind", "note", "from")},
                         {"kind": "hold", "note": "laptop berat", "from": "berjalan"})
        st = self.read_json("timer-state.json")
        self.assertEqual((st["state"], st["label"]), ("paused", "#1 Write the guide"))
        self.assertGreater(it["holdTimerSec"], 29 * 60)
        # the audit event of today ended now (30 min estimate -> it was ending later), no new event for hold
        evs = self.events()
        self.assertLess(core.parse_iso(evs["audit-1"]["end"]), core.parse_iso(run_end))
        self.assertEqual(sorted(evs), ["audit-1"])
        rc, out, err = self.run_cli("audit", "hold", "1")
        self.assertEqual(rc, 1)
        self.assertIn("sudah hold", err)
        rc, out, err = self.run_cli("audit", "resume", "1")
        self.assertEqual(rc, 0, err)
        self.assertIn("audit #1: lanjut, status berjalan (hold: laptop berat)", out)
        it = self.item("1")
        self.assertEqual(it["status"], "berjalan")
        for k in ("holdFrom", "holdReason", "heldAt", "holdTimerSec"):
            self.assertNotIn(k, it)
        self.assertEqual({k: it["history"][-1][k] for k in ("kind", "to")}, {"kind": "lanjut", "to": "berjalan"})
        st = self.read_json("timer-state.json")
        self.assertEqual((st["state"], st["label"]), ("running", "#1 Write the guide"))
        self.assertLessEqual(st["remainingSec"], 30 * 60)
        self.assertEqual(it["calKey"], "audit-1-1")
        self.assertIn("audit-1-1", self.events())
        # done ends the resumed event (calKey), not the first one again
        first_end = self.events()["audit-1"]["end"]
        self.run_cli("audit", "done", "1")
        evs = self.events()
        self.assertEqual(evs["audit-1"]["end"], first_end)
        self.assertNotIn("calKey", self.item("1"))
        rc, out, err = self.run_cli("audit", "resume", "1")
        self.assertEqual(rc, 1)
        self.assertIn("tidak sedang hold", err)

    def test_hold_from_review_resumes_review(self):
        self.init_audit()
        core.timer_command("start", "5", "Other task")
        rc, out, err = self.run_cli("audit", "hold", "2")
        self.assertEqual(rc, 0, err)
        self.assertNotIn("timer", out)
        self.assertEqual(self.read_json("timer-state.json")["label"], "Other task")
        rc, out, err = self.run_cli("audit", "resume", "2")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.item("2")["status"], "review")
        self.assertEqual(self.read_json("timer-state.json")["state"], "running")
        # hold -> done does not reset a timer that belongs to another task
        self.run_cli("audit", "hold", "2")
        rc, out, err = self.run_cli("audit", "done", "2")
        self.assertNotIn("timer: reset", out)
        self.assertEqual(self.read_json("timer-state.json")["label"], "Other task")
        rc, out, err = self.run_cli("audit", "hold", "2")
        self.assertEqual(rc, 1)

    def test_old_data_without_new_fields(self):
        self.init_audit()
        d = self.read_json("audit.json")
        d["items"][0]["status"] = "hold"   # hold without holdFrom (hand-edited / older writer)
        self.write_json("audit.json", d)
        rc, out, err = self.run_cli("audit", "resume", "1")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.item("1")["status"], "berjalan")

    def notes_today(self):
        p = os.path.join(self.home, "notes", core.today_str() + ".txt")
        return open(p, encoding="utf-8").read().splitlines() if os.path.exists(p) else []

    def test_status_changes_logged_to_notes(self):
        self.init_audit()
        self.run_cli("note", "manual line")
        long_task = "A" * 80
        self.run_cli("audit", "add", "Web", long_task, "Rendah", "15")
        for args in (("start", "1"), ("waitpr", "1", "ready"), ("review", "1", "#817"), ("revise", "1", "fix copy"),
                     ("hold", "1", "laptop berat"), ("resume", "1"), ("done", "1", "#817"), ("cancel", "3", "dropped")):
            rc, out, err = self.run_cli("audit", *args)
            self.assertEqual(rc, 0, err)
        self.run_cli("notify", "Deploy beres", "isi", "--item", "1")
        self.run_cli("notify", "Deploy beres", "isi", "--item", "1")   # identical line in a row -> once
        lines = [l[6:] for l in self.notes_today()]
        self.assertEqual(lines, [
            "manual line",
            "#3 \u2192 Ditambahkan \u00b7 Rendah, 15 menit \u2014 " + "A" * 59 + "\u2026",
            "#1 \u2192 Berjalan \u2014 Write the guide",
            "#1 \u2192 Menunggu PR \u00b7 ready \u2014 Write the guide",
            "#1 \u2192 Review \u00b7 my-app#817 \u2014 Write the guide",
            "#1 \u2192 Revisi ke-1 \u00b7 fix copy \u2014 Write the guide",
            "#1 \u2192 Hold \u00b7 laptop berat \u2014 Write the guide",
            "#1 \u2192 Lanjut (revisi) \u2014 Write the guide",
            "#1 \u2192 Selesai \u00b7 my-app#817 \u2014 Write the guide",
            "#3 \u2192 Batal \u00b7 dropped \u2014 " + "A" * 59 + "\u2026",
            "PM: Deploy beres (#1)",
        ])
        self.assertRegex(self.notes_today()[1], r"^\d{2}:\d{2} #3")

    def test_autolog_can_be_turned_off(self):
        self.init_audit()
        c = self.read_json("config.json")
        c["notes"] = {"autoLog": False}
        self.write_json("config.json", c)
        self.run_cli("audit", "start", "1")
        self.run_cli("notify", "x")
        self.assertEqual(self.notes_today(), [])
        rc, out, err = self.run_cli("config", "set", "notes.autoLog", "true")
        self.assertEqual(rc, 0, err)
        self.run_cli("audit", "hold", "1")
        self.assertEqual(len(self.notes_today()), 1)

    def test_autolog_keeps_editor_text(self):
        # a web/app editor that read the file before the status change still merges its edit with the new line
        self.init_audit()
        base = core.notes_get()["text"]
        core.audit_start("1", wait=False)
        r = core.notes_save(core.today_str(), base + "typed in editor\n", baseline=base)
        self.assertNotIn("conflictBackup", r)
        self.assertIn("typed in editor", r["text"])
        self.assertIn("\u2192 Berjalan", r["text"])

    def test_hook_cli_silent(self):
        rc, out, err = self.run_cli("hook", stdin=b'{"hook_event_name":"Notification","message":"x"}')
        self.assertEqual((rc, out), (0, ""))
        rc, out, err = self.run_cli("hook", "--bogus", stdin=b"")
        self.assertEqual((rc, out), (0, ""))

    def test_head_closes_pipe_early(self):
        self.init_audit()
        p1 = subprocess.Popen([sys.executable, DESKCTL, "audit", "start", "1"], stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, env=dict(os.environ))
        p1.stdout.close()  # reader gone before deskctl prints anything
        self.assertEqual(p1.wait(), 0)
        self.assertEqual([i for i in self.read_json("audit.json")["items"] if i["id"] == "1"][0]["status"], "berjalan")

    def test_version_and_help(self):
        rc, out, _ = self.run_cli("version")
        self.assertTrue(out.startswith("deskctl "))
        rc, out, _ = self.run_cli("help")
        self.assertIn("deskctl serve", out)

    def test_no_posix_only_imports_unguarded(self):
        src = open(os.path.join(os.path.dirname(DESKCTL), "deskwidgets", "core.py"), encoding="utf-8").read()
        self.assertIn("except ImportError:  # Windows", src)


class ServeProcessTest(DataDirTest):
    def test_ready_line_and_sigterm(self):
        import signal
        import time
        import urllib.request
        tok = os.path.join(self.home, "tok")
        kw = {}
        if os.name == "nt":
            # Own process group so CTRL_BREAK_EVENT reaches only the server (handled as SIGBREAK).
            kw["creationflags"] = subprocess.CREATE_NEW_PROCESS_GROUP
        p = subprocess.Popen([sys.executable, DESKCTL, "serve", "--port", "0", "--token-file", tok],
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=dict(os.environ), **kw)
        try:
            line = p.stdout.readline().decode().strip()
            self.assertRegex(line, r"^DESKWIDGETS_READY http://127\.0\.0\.1:\d+$")
            url = line.split()[1]
            with urllib.request.urlopen(url + "/api/health", timeout=5) as r:
                self.assertTrue(json.loads(r.read().decode())["ok"])
            self.assertTrue(open(tok).read().strip())
        finally:
            p.send_signal(signal.CTRL_BREAK_EVENT if os.name == "nt" else signal.SIGTERM)
            t0 = time.time()
            rc = p.wait(timeout=10)
        self.assertEqual(rc, 0)
        self.assertLess(time.time() - t0, 5)
        self.assertFalse(os.path.exists(tok))


if __name__ == "__main__":
    unittest.main()


class ProfileTasksTest(DataDirTest):
    """Each profile has its own task list: developer = audit.json, others = tasks-<profile>.json."""

    def run_cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ))
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def items(self, name):
        return [(i["id"], i["task"], i["status"]) for i in self.read_json(name)["items"]]

    def test_files(self):
        self.assertEqual(core.tasks_file("developer"), "audit.json")
        self.assertEqual(core.tasks_file(None), "audit.json")
        self.assertEqual(core.tasks_file("Desain"), "tasks-design.json")
        self.assertEqual(core.tasks_file("marketing"), "tasks-marketing.json")
        with core.tasks_profile("design"):
            self.assertEqual(os.path.basename(core.audit_path()), "tasks-design.json")
            self.assertEqual(core.audit_read()["items"], [])                  # starts empty, no migration
        self.assertEqual(os.path.basename(core.audit_path()), "audit.json")

    def test_task_follows_active_profile_audit_stays_on_audit_json(self):
        self.init_audit()
        before = self.read_json("audit.json")
        rc, out, err = self.run_cli("config", "set", "profile.name", "design")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("task", "add", "Visual", "Banner", "Sedang", "30")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.items("tasks-design.json"), [("1", "Banner", "belum")])
        rc, out, err = self.run_cli("task", "start", "1")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.items("tasks-design.json"), [("1", "Banner", "berjalan")])
        # schedule.json is written on every OS; never the developer's audit-1 event.
        self.assertEqual([e["key"] for e in self.read_json("schedule.json")["events"]], ["design-audit-1"])
        if core.platform_name() == "darwin":                         # macOS also queues it for the app
            q = os.path.join(self.home, "calendar-queue")
            queued = [self.read_json(os.path.join(q, f)).get("key") for f in os.listdir(q)]
            self.assertEqual(queued, ["design-audit-1"])
        # deskctl audit (the PM) still works on audit.json whatever the active profile is.
        rc, out, err = self.run_cli("audit", "list")
        self.assertIn("Write the guide", out)
        self.assertNotIn("Banner", out)
        self.assertEqual(self.read_json("audit.json"), before)
        rc, out, err = self.run_cli("audit", "add", "Kanal", "Post IG", "Tinggi", "20", "--profile", "marketing")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.items("tasks-marketing.json"), [("1", "Post IG", "belum")])
        rc, out, err = self.run_cli("task", "list", "--profile=developer")
        self.assertIn("Fix the button", out)
        rc, out, err = self.run_cli("task", "done", "9")
        self.assertEqual(rc, 1)
        self.assertIn("tidak ada di tasks-design.json", err)
        rc, out, err = self.run_cli("task", "list", "--profile", "sales")
        self.assertEqual(rc, 2)
        self.assertIn("profil tidak dikenal", err)
