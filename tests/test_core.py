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


class HookTest(DataDirTest):
    def test_only_pm_session(self):
        ev = {"hook_event_name": "Notification", "message": "Claude is waiting for your input", "cwd": "/tmp/x"}
        core.hook(json.dumps(ev), env={})
        self.assertFalse(os.path.exists(core.hook_event_path()))
        core.hook(json.dumps(ev), env={"DESKWIDGETS_ROLE": "dev"})
        self.assertFalse(os.path.exists(core.hook_event_path()))
        core.hook(json.dumps(ev), env={"DESKWIDGETS_ROLE": "pm"})
        e = self.read_json("pm-hook-event.json")
        self.assertEqual(e["type"], "idle_prompt")
        d = core.hook_dialog(True)
        self.assertEqual((d["kind"], d["canReply"]), ("question", True))
        core.hook(json.dumps({"hook_event_name": "Stop"}), clear=True, env={"DESKWIDGETS_ROLE": "pm"})
        self.assertFalse(os.path.exists(core.hook_event_path()))

    def test_pm_cwd(self):
        sub = os.path.join(self.home, "pm", "sub")
        os.makedirs(sub)
        self.write_json("config.json", {"version": 2, "pm": {"cwd": [os.path.join(self.home, "pm")]}})
        core.hook(json.dumps({"hook_event_name": "Notification", "message": "needs permission", "cwd": sub}), env={})
        self.assertEqual(core.hook_dialog(False)["answerInTerminal"], True)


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
