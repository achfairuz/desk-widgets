"""DeskWidgets Mobile: pairing, device tokens and every /api/mobile endpoint (contract: docs/mobile-api.md)."""

import datetime
import json
import os
import socket
import stat
import subprocess
import sys
import time
import unittest

from helpers import DESKCTL, DataDirTest, ServerTest
from test_agents import PROCEED, FakeHerdr, pane

from deskwidgets import agents, backends, core, lan, mobile, qr


class MobileServerTest(ServerTest):
    def setUp(self):
        ServerTest.setUp(self)
        self.srv.mobile_api = True
        os.environ["DESKWIDGETS_TAILSCALE_IP"] = "100.101.102.103"
        os.environ["DESKWIDGETS_LAN_IP"] = "192.168.7.20"
        mobile.reset_cache()
        mobile.RUNNER = None
        self.init_audit()
        self.token = None

    def tearDown(self):
        mobile.RUNNER = None
        mobile.reset_cache()
        os.environ.pop("DESKWIDGETS_TAILSCALE_IP", None)
        os.environ.pop("DESKWIDGETS_LAN_IP", None)
        ServerTest.tearDown(self)

    def pair(self, name="HP Fairuz"):
        code = mobile.pair_start()["code"]
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": code, "deviceName": name, "platform": "android"},
                                token=False)
        self.assertEqual(st, 200, r)
        self.token = r["deviceToken"]
        return r

    def m(self, method, path, body=None, token=None, headers=None):
        h = dict(headers or {})
        tok = self.token if token is None else token
        if tok:
            h["Authorization"] = "Bearer " + tok
        st, r, _ = self.request(method, "/api/mobile" + path, body, token=False, headers=h)
        return st, r

    def dry_log(self):
        try:
            with open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8") as f:
                return f.read()
        except OSError:
            return ""


class PairingTest(MobileServerTest):
    def test_pair_gives_a_token_and_stores_only_its_hash(self):
        p = mobile.pair_start()
        self.assertRegex(p["code"], r"^\d{6}$")
        fp = lan.fingerprint()
        self.assertRegex(fp, r"^[0-9a-f]{64}$")
        self.assertEqual(p["url"], "deskwidgets://pair?host=192.168.7.20&port=47823&code=%s&name=%s"
                                   "&lan=192.168.7.20&ts=100.101.102.103&fp=%s" % (
            p["code"], mobile.quote(mobile.mac_name()[:40], safe=""), fp))
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": p["code"], "deviceName": "Pixel", "platform": "Android"},
                                token=False)
        self.assertEqual(st, 200)
        self.assertEqual(sorted(r), ["addresses", "deviceId", "deviceToken", "fp", "macName", "port", "profile",
                                     "relay"])
        self.assertEqual((r["fp"], r["port"]), (fp, 47823))
        self.assertEqual(r["addresses"], {"lan": ["192.168.7.20"], "tailscale": "100.101.102.103"})
        self.assertEqual(r["profile"], "developer")
        with open(os.path.join(self.home, "mobile-devices.json"), encoding="utf-8") as f:
            raw = f.read()
        self.assertNotIn(r["deviceToken"], raw)
        dev = json.loads(raw)["devices"][0]
        self.assertEqual((dev["id"], dev["name"], dev["platform"]), (r["deviceId"], "Pixel", "android"))
        self.assertEqual(len(dev["tokenHash"]), 64)
        for f in ("mobile-devices.json", "mobile-pairing.json"):
            if os.name == "posix":
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.home, f)).st_mode), 0o600, f)
        # single use
        st, r2, _ = self.request("POST", "/api/mobile/pair", {"code": p["code"], "deviceName": "x", "platform": "ios"}, token=False)
        self.assertEqual((st, r2["error"]), (410, "expired"))

    def test_wrong_code_five_times_locks_for_five_minutes(self):
        p = mobile.pair_start()
        wrong = "%06d" % ((int(p["code"]) + 1) % 1000000)
        for n in range(4):
            st, r, _ = self.request("POST", "/api/mobile/pair", {"code": wrong}, token=False)
            self.assertEqual((st, r["error"]), (403, "wrong_code"), n)
            self.assertIn("message", r)
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": wrong}, token=False)
        self.assertEqual((st, r["error"]), (429, "locked"))
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": p["code"]}, token=False)
        self.assertEqual((st, r["error"]), (429, "locked"))
        self.assertEqual(mobile.devices(), [])
        # a new code during the lock does not help; after the lock it does
        code = mobile.pair_start()["code"]
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": code}, token=False)
        self.assertEqual(st, 429)
        d = self.read_json("mobile-pairing.json")
        d["lockedUntil"] = (datetime.datetime.now().astimezone() - datetime.timedelta(seconds=1)).isoformat()
        self.write_json("mobile-pairing.json", d)
        code = mobile.pair_start()["code"]
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": code}, token=False)
        self.assertEqual(st, 200)

    def test_expired_code(self):
        p = mobile.pair_start()
        d = self.read_json("mobile-pairing.json")
        d["expiresAt"] = (datetime.datetime.now().astimezone() - datetime.timedelta(seconds=1)).isoformat()
        self.write_json("mobile-pairing.json", d)
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": p["code"]}, token=False)
        self.assertEqual((st, r["error"]), (410, "expired"))
        self.assertNotIn("fails", self.read_json("mobile-pairing.json"))

    def test_auth(self):
        st, r = self.m("GET", "/home", token="")
        self.assertEqual((st, r["error"]), (401, "unauthorized"))
        st, r = self.m("GET", "/home", token="nope")
        self.assertEqual(st, 401)
        # the web UI token is not a device token, and a device token is not the web UI token
        st, r, _ = self.request("GET", "/api/mobile/home")
        self.assertEqual(st, 401)
        dev = self.pair()
        st, r = self.m("GET", "/home")
        self.assertEqual(st, 200)
        st, _, _ = self.request("GET", "/api/state", token=self.token)
        self.assertEqual(st, 401)
        st, _, _ = self.request("GET", "/api/mobile/home?token=" + self.token, token=False)
        self.assertEqual(st, 401)       # ?token= only for the event stream
        mobile.revoke(dev["deviceId"])
        st, r = self.m("GET", "/home")
        self.assertEqual(st, 401)

    def test_host_check_and_error_shape(self):
        self.pair()
        st, r = self.m("GET", "/home", headers={"Host": "evil.example:80"})
        self.assertEqual(st, 403)
        self.assertEqual(sorted(r), ["error", "message"])
        st, r = self.m("GET", "/nothing")
        self.assertEqual((st, r["error"]), (404, "not_found"))
        st, r = self.m("GET", "/home", headers={"Origin": "http://evil.example"})
        self.assertEqual(st, 403)

    def test_mobile_api_is_off_without_the_flag(self):
        self.srv.mobile_api = False
        st, r, _ = self.request("POST", "/api/mobile/pair", {"code": "000000"}, token=False)
        self.assertEqual((st, r["error"]), (404, "mobile_disabled"))

    def test_other_computers_only_get_the_mobile_api(self):
        self.pair()
        orig = self.server_mod.Handler._is_local
        self.server_mod.Handler._is_local = lambda h: False
        try:
            self.assertEqual(self.request("GET", "/api/state")[0], 403)
            self.assertEqual(self.request("GET", "/", token=False)[0], 403)
            self.assertEqual(self.request("GET", "/api/health", token=False)[0], 200)
            self.assertEqual(self.m("GET", "/home")[0], 200)
        finally:
            self.server_mod.Handler._is_local = orig


class DataTest(MobileServerTest):
    def setUp(self):
        MobileServerTest.setUp(self)
        self.pair()

    def test_home(self):
        core.timer_command("start", 20, "Audit #46")
        core.schedule_add("Review #30 PPN", (datetime.datetime.now() + datetime.timedelta(minutes=5)).strftime("%H:%M"), "30", wait=False)
        st, h = self.m("GET", "/home")
        self.assertEqual(st, 200)
        for k in ("mac", "profile", "pmTarget", "actions", "running", "tasksSummary", "tools", "palette", "kpi",
                  "channels", "links"):
            self.assertIn(k, h)
        self.assertEqual(h["mac"]["connected"], True)
        self.assertEqual(h["profile"], "developer")
        self.assertEqual(h["pmTarget"], {"pane": "pm:0.0", "label": "pm:0.0"})
        self.assertEqual(h["tasksSummary"], {"dikerjakan": 0, "review": 1, "hold": 0, "selesai": 0})
        t = next(r for r in h["running"] if r["kind"] == "timer")
        self.assertEqual((t["detail"], t["running"]), ("Audit #46", True))
        self.assertTrue(1190 <= t["remainingSec"] <= 1200)
        if datetime.datetime.now().hour < 23:
            self.assertIn("Review #30 PPN", [r.get("title") for r in h["running"] if r["kind"] == "schedule"])
        self.assertIn("xcode", [x["id"] for x in h["tools"]])
        self.assertEqual((h["palette"], h["kpi"], h["channels"], h["links"]), ([], [], [], []))

    def test_home_follows_the_profile(self):
        core.palette_new("Brand", ["#F5B544", "#112233"])
        core.links_add("Brief", "https://example.com/brief")
        core.kpi_add("Leads", 100, 40)
        core.figma_add("https://www.figma.com/design/abc/Landing-Page")
        st, r = self.m("POST", "/profile", {"profile": "desain"})
        self.assertEqual((st, r), (200, {"profile": "design"}))
        self.assertEqual(self.read_json("config.json")["profile"]["name"], "design")
        h = self.m("GET", "/home")[1]
        self.assertEqual(h["profile"], "design")
        self.assertEqual(h["palette"], ["#F5B544", "#112233"])
        self.assertEqual(h["links"], [{"id": "link-1", "label": "Brief", "url": "https://example.com/brief"}])
        self.assertEqual(h["kpi"], [])
        ids = [x["id"] for x in h["tools"]]
        self.assertIn("figma", ids)
        self.assertIn("figma-1", ids)
        self.assertNotIn("xcode", ids)
        h = self.m("POST", "/profile", {"profile": "marketing"}) and self.m("GET", "/home")[1]
        self.assertEqual(h["kpi"][0]["label"], "Leads")
        self.assertEqual([x["id"] for x in h["tools"]][:2], ["meta-ads", "analytics"])
        st, r = self.m("POST", "/profile", {"profile": "boss"})
        self.assertEqual((st, r["error"]), (400, "bad_profile"))

    def test_tasks_list_filter_and_counts(self):
        st, r = self.m("GET", "/tasks")
        self.assertEqual(st, 200)
        self.assertEqual([t["id"] for t in r["items"]], ["1", "2"])
        self.assertEqual(sorted(r["items"][1]), ["area", "id", "num", "pr", "priority", "status", "title", "updatedAt"])
        self.assertEqual((r["items"][1]["num"], r["items"][1]["title"], r["items"][1]["pr"]), (2, "Fix the button", "app#12"))
        self.assertEqual((r["counts"]["belum"], r["counts"]["review"], r["counts"]["dikerjakan"]), (1, 1, 0))
        self.assertEqual([t["id"] for t in self.m("GET", "/tasks?status=review")[1]["items"]], ["2"])
        self.assertEqual([t["id"] for t in self.m("GET", "/tasks?q=guide")[1]["items"]], ["1"])
        self.assertEqual([t["id"] for t in self.m("GET", "/tasks?status=belum&q=button")[1]["items"]], [])

    def test_task_status_developer_uses_the_deskctl_transitions(self):
        st, t = self.m("POST", "/tasks/1/status", {"status": "berjalan"})
        self.assertEqual((st, t["status"]), (200, "berjalan"))
        self.assertIsNotNone(t["updatedAt"])
        it = self.read_json("audit.json")["items"][0]
        self.assertEqual(it["history"][-1]["kind"], "mulai")
        self.assertEqual(core.timer_state()["state"], "running")          # same as `deskctl audit start`
        self.assertEqual(self.m("POST", "/tasks/1/status", {"status": "hold"})[1]["status"], "hold")
        self.assertEqual(self.m("POST", "/tasks/1/status", {"status": "berjalan"})[1]["status"], "berjalan")
        self.assertEqual(self.read_json("audit.json")["items"][0]["history"][-1]["kind"], "lanjut")
        self.assertEqual(self.m("POST", "/tasks/1/status", {"status": "selesai"})[1]["status"], "selesai")
        self.assertEqual(self.m("GET", "/home")[1]["tasksSummary"]["selesai"], 1)
        st, r = self.m("POST", "/tasks/1/status", {"status": "dibatalkan"})
        self.assertEqual((st, r["error"]), (400, "bad_status"))
        st, r = self.m("POST", "/tasks/99/status", {"status": "selesai"})
        self.assertEqual((st, r["error"]), (404, "not_found"))

    def test_task_status_manual_profiles(self):
        mobile.set_profile("marketing")
        self.assertEqual(self.m("GET", "/tasks")[1]["items"], [])          # its own list, not audit.json
        self.write_json("tasks-marketing.json", {"title": "Konten", "items": [
            {"id": "1", "area": "IG", "task": "Post the promo", "status": "belum"}]})
        self.assertEqual(self.m("GET", "/tasks")[1]["items"][0]["title"], "Post the promo")
        st, t = self.m("POST", "/tasks/1/status", {"status": "berjalan"})
        self.assertEqual((st, t["status"]), (200, "berjalan"))
        self.assertEqual(core.timer_state()["state"], "idle")             # manual mode: no timer
        self.assertEqual(self.m("POST", "/tasks/1/status", {"status": "selesai"})[1]["status"], "selesai")
        self.assertIn("finishedAt", self.read_json("tasks-marketing.json")["items"][0])
        self.assertEqual(self.read_json("audit.json")["items"][0]["status"], "belum")
        self.assertEqual(self.m("GET", "/home")[1]["tasksSummary"]["selesai"], 1)
        st, r = self.m("POST", "/tasks/1/status", {"status": "review"})
        self.assertEqual((st, r["error"]), (400, "bad_status"))

    def owned_by(self, name, pane):
        d = self.read_json(name)
        d["items"][0]["owner"] = {"pane": pane, "paneBackend": "tmux", "tab": "bug"}
        self.write_json(name, d)

    def test_pm_send_about_a_task_goes_to_its_owner(self):
        self.owned_by("audit.json", "%9")
        st, r = self.m("POST", "/pm/send", {"text": "Sudah sampai mana?", "item": "#1"})
        self.assertEqual((st, r["pane"], r["label"]), (200, "%9", "bug"))
        self.assertIn("-t %9", self.dry_log())
        self.assertIn("[Widget Audit #1] Sudah sampai mana?", self.dry_log())
        self.assertEqual(core.history_read()[-1]["item"], "1")
        mine = self.m("GET", "/pm/messages")[1]["items"][0]
        self.assertEqual((mine["item"], mine["pane"]), ("1", "%9"))
        core.reply("Hampir selesai", "1", env_origin=False)
        self.assertEqual(self.m("GET", "/pm/messages")[1]["items"][-1]["item"], "1")
        # without a task (or an unknown one) the usual target
        self.assertEqual(self.m("POST", "/pm/send", {"text": "halo"})[1]["pane"], "pm:0.0")
        self.assertEqual(self.m("POST", "/pm/send", {"text": "halo", "item": "77"})[1]["pane"], "pm:0.0")
        self.assertEqual(self.m("POST", "/pm/send", {"text": "x", "item": "1; rm"})[0], 400)

    def test_pm_send_item_uses_the_list_of_the_active_profile(self):
        self.owned_by("audit.json", "%9")
        self.write_json("tasks-design.json", {"items": [{"id": "1", "task": "Poster", "status": "belum"}]})
        self.owned_by("tasks-design.json", "%4")
        mobile.set_profile("design")
        self.assertEqual(self.m("POST", "/pm/send", {"text": "Posternya?", "item": "1"})[1]["pane"], "%4")

    def test_dialog_reply_about_a_task_goes_to_its_owner_but_keys_do_not(self):
        self.owned_by("audit.json", "%9")
        d = {"id": "x", "pane": "%7", "paneBackend": "tmux"}
        self.assertEqual(backends.answer_dialog(d, "reply", "ya", "1")[1]["target"], "%9")
        self.assertEqual(backends.answer_dialog(d, "allow", "", "1")[1]["target"], "%7")

    def test_pm_send_and_messages(self):
        st, r = self.m("POST", "/pm/send", {"text": "Status #46?", "via": "voice"})
        self.assertEqual((st, r["state"]), (200, "sent"))
        self.assertIn("Status #46?", self.dry_log())                       # went to the PM pane like the widget
        self.assertIn("pm:0.0", self.dry_log())
        self.assertEqual(core.history_read()[0]["text"], "Status #46?")    # and into the widget's history
        st, ms = self.m("GET", "/pm/messages")
        self.assertEqual(st, 200)
        self.assertEqual(ms["pmWorking"], False)
        self.assertEqual(len(ms["items"]), 1)
        me = ms["items"][0]
        self.assertEqual((me["id"], me["from"], me["text"], me["via"], me["state"]),
                         (r["id"], "me", "Status #46?", "voice", "sent"))
        time.sleep(1.1)
        core.reply("Sudah 80%, tinggal tes.", env_origin=False)
        ms = self.m("GET", "/pm/messages")[1]
        self.assertEqual([(x["from"], x["state"]) for x in ms["items"]], [("me", "replied"), ("pm", "received")])
        self.assertEqual(ms["items"][1]["text"], "Sudah 80%, tinggal tes.")
        self.assertEqual([x["from"] for x in self.m("GET", "/pm/messages?after=" + r["id"])[1]["items"]], ["pm"])
        # terminal.target is not a recorded session (it may be an agent name): a later PM message from any pane
        # counts as the reply
        time.sleep(1.1)
        r2 = self.m("POST", "/pm/send", {"text": "dan #47?"})[1]
        os.environ["TMUX_PANE"] = "%9"
        try:
            core.reply("Belum mulai.")
        finally:
            os.environ.pop("TMUX_PANE")
        mine = [x for x in self.m("GET", "/pm/messages")[1]["items"] if x["id"] == r2["id"]][0]
        self.assertEqual((mine["state"], mine["pane"]), ("replied", "pm:0.0"))
        st, e = self.m("POST", "/pm/send", {"text": "  "})
        self.assertEqual((st, e["error"]), (400, "bad_request"))
        st, e = self.m("POST", "/pm/send", {"text": "hi", "target": "w9:p9"})
        self.assertEqual((st, e["error"]), (400, "unknown_target"))

    def test_pm_send_to_a_chosen_session_and_states(self):
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": "%1", "backend": "tmux", "tab": "pm:main", "at": core.now_iso(), "event": "Notification"},
            {"pane": "%2", "backend": "tmux", "tab": "pm:side", "at": core.now_iso(), "event": "Notification"}]})
        self.assertEqual(self.m("GET", "/home")[1]["pmTarget"], {"pane": "%1", "label": "pm:main"})
        st, r = self.m("POST", "/pm/send", {"text": "ke sisi", "target": "%2"})
        self.assertEqual((st, r["pane"], r["label"]), (200, "%2", "pm:side"))
        self.assertIn("-t %2", self.dry_log())
        self.assertEqual(self.m("GET", "/pm/messages")[1]["items"][0]["state"], "sent")
        # the PM session saw the prompt (UserPromptSubmit hook) → received
        s = self.read_json("pm-sessions.json")
        s["sessions"][1].update({"event": "UserPromptSubmit",
                                 "at": (datetime.datetime.now().astimezone() + datetime.timedelta(seconds=2)).isoformat()})
        self.write_json("pm-sessions.json", s)
        self.assertEqual(self.m("GET", "/pm/messages")[1]["items"][0]["state"], "received")

    def hook_question(self, message="Mau lanjut deploy?", typ=""):
        raw = {"hook_event_name": "Notification", "message": message, "session_id": "s1"}
        if typ:
            raw["notification_type"] = typ
        core.hook(json.dumps(raw), env={"DESKWIDGETS_ROLE": "pm", "TMUX_PANE": "%7"}, cwd=self.home)

    def test_only_permission_requests_are_actions(self):
        self.hook_question()                       # a plain notification (idle etc.) never asks the phone
        self.assertEqual(self.m("GET", "/home")[1]["actions"], [])

    def two_sessions(self):
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": "%1", "backend": "tmux", "tab": "widget", "at": "2026-12-08T10:00:00+07:00", "event": "Notification"},
            {"pane": "%2", "backend": "tmux", "tab": "bug", "at": "2026-12-08T09:00:00+07:00", "event": "Notification"},
            # not a PM session (other workspace): never listed
            {"pane": "%3", "backend": "tmux", "tab": "prog-1", "workspace": "stack", "at": core.now_iso()}]})

    def test_pm_sessions_list(self):
        self.assertEqual(self.m("GET", "/pm/sessions"), (200, {"items": []}))
        self.two_sessions()
        st, r = self.m("GET", "/pm/sessions")
        self.assertEqual(st, 200)
        self.assertEqual(r["items"], [
            {"pane": "%1", "label": "widget", "tab": "widget", "workspace": "", "status": "idle", "active": True,
             "lastAt": "2026-12-08T10:00:00+07:00", "title": "", "since": None},
            {"pane": "%2", "label": "bug", "tab": "bug", "workspace": "", "status": "idle", "active": False,
             "lastAt": "2026-12-08T09:00:00+07:00", "title": "", "since": None}])
        # terminal.follow = fixed: `active` is where pm/send really goes
        c = core.load_config()
        c["terminal"].update({"follow": "fixed", "target": "%2"})
        core.save_config(c)
        self.assertEqual([x["active"] for x in self.m("GET", "/pm/sessions")[1]["items"]], [False, True])
        self.assertEqual(self.m("GET", "/pm/sessions", token="salah")[0], 401)

    def test_pm_messages_filtered_by_pane(self):
        self.two_sessions()
        first = self.m("POST", "/pm/send", {"text": "untuk widget"})[1]["id"]
        self.m("POST", "/pm/send", {"text": "untuk bug", "target": "%2"})
        for pane_id, text in (("%2", "balasan bug"), ("%1", "balasan widget")):
            os.environ["TMUX_PANE"] = pane_id
            core.reply(text)
            os.environ.pop("TMUX_PANE")
        core.reply("tanpa pane", env_origin=False)
        self.assertEqual([x["pane"] for x in self.m("GET", "/pm/messages")[1]["items"]],
                         ["%1", "%2", "%2", "%1", ""])

        def texts(query):
            st, r = self.m("GET", "/pm/messages?" + query)
            self.assertEqual(st, 200)
            return [x["text"] for x in r["items"]]
        self.assertEqual(texts("pane=%252"), ["untuk bug", "balasan bug"])
        # messages without a pane belong to the active session
        self.assertEqual(texts("pane=%251"), ["untuk widget", "balasan widget", "tanpa pane"])
        self.assertEqual(texts("pane=%251&after=" + first), ["balasan widget", "tanpa pane"])
        self.assertEqual(texts("pane=w9:p9"), [])
        self.assertEqual(len(texts("pane=")), 5)

    def test_pm_permission_action(self):
        self.hook_question("Claude needs your permission to use Bash", "permission_prompt")
        # A PM session used more recently: the answer must not go there.
        core.hook(json.dumps({"hook_event_name": "UserPromptSubmit", "session_id": "s2"}),
                  env={"DESKWIDGETS_ROLE": "pm", "TMUX_PANE": "%8"}, cwd=self.home)
        # Same result with and without herdr on this machine (CI has none): herdr cannot be asked about any pane.
        real_exe = core.herdr_exe
        core.herdr_exe = lambda c=None: None
        self.addCleanup(setattr, core, "herdr_exe", real_exe)
        # The pane's screen cannot be read (dry run): no options, answered in the terminal (never a blind Enter).
        a = self.m("GET", "/home")[1]["actions"][0]
        self.assertEqual((a["kind"], a["title"]), ("pmQuestion", "Claude needs your permission to use Bash"))
        self.assertEqual(a["pane"], "%7")
        self.assertTrue(a["id"].startswith("dlg-"))
        self.assertEqual(a["options"], [])
        self.assertTrue(a["subtitle"].startswith("Jawab di terminal"))
        self.assertEqual(self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "allow"})[0], 400)
        self.assertEqual(self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "cancel"})[0], 400)
        # The screen shows the permission prompt: its own options.
        screen = {"text": PROCEED}
        real_read = core.read_pane_screen
        core.read_pane_screen = lambda o, c=None: screen["text"]
        self.addCleanup(setattr, core, "read_pane_screen", real_read)
        a = self.m("GET", "/home")[1]["actions"][0]
        self.assertEqual([o["id"] for o in a["options"]], ["opt-1", "opt-2", "opt-3", "cancel"])
        self.assertEqual(a["options"][0]["label"], "Yes")
        self.assertTrue(a["subtitle"].startswith("Izin · Bash command"))
        self.assertFalse(a["canReply"])
        st, r = self.m("POST", "/actions/%s/answer" % a["id"], {"text": "teks"})
        self.assertEqual(st, 400)
        self.assertEqual(self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "opt-9"})[0], 400)
        st, r = self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "allow"})
        self.assertEqual((st, r["sent"], r["pane"]), (200, "allow", "%7"))
        self.assertIn("send-keys -t %7 Enter", self.dry_log())              # the pane that asked
        self.assertNotIn("herdr", self.dry_log())                           # on its own backend (tmux)
        screen["text"] = "⏺ Pushed.\n> \n"                                 # answered: the dialog is gone
        self.assertEqual(self.m("GET", "/home")[1]["actions"], [])
        st, r = self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "allow"})
        self.assertEqual((st, r["error"]), (409, "gone"))

    def test_pm_question_action_from_screen(self):
        from test_agents import ASK4
        self.hook_question("Claude needs your permission", "permission_prompt")
        real_read = core.read_pane_screen
        core.read_pane_screen = lambda o, c=None: ASK4
        self.addCleanup(setattr, core, "read_pane_screen", real_read)
        a = self.m("GET", "/home")[1]["actions"][0]
        self.assertEqual(a["title"], "Ke lingkungan mana build ini di-deploy?")
        self.assertEqual([o["label"] for o in a["options"]], ["Staging", "Production", "Keduanya", "Batalkan"])
        self.assertEqual(a["options"][1]["description"], "Pengguna sungguhan")
        self.assertTrue(a["canReply"])
        st, r = self.m("POST", "/actions/%s/answer" % a["id"], {"optionId": "opt-2"})
        self.assertEqual((st, r["sent"], r["pane"]), (200, "choose", "%7"))
        self.assertEqual(self.dry_log().count("send-keys -t %7 Down"), 1)
        self.assertIn("send-keys -t %7 Enter", self.dry_log())

    def test_timer(self):
        st, t = self.m("POST", "/timer", {"action": "start", "minutes": 15, "label": "Fokus"})
        self.assertEqual((st, t["running"], t["label"], t["totalSec"]), (200, True, "Fokus", 900))
        t = self.m("POST", "/timer", {"action": "pause"})[1]
        self.assertEqual((t["state"], t["running"]), ("paused", False))
        t = self.m("POST", "/timer", {"action": "resume"})[1]
        self.assertEqual((t["running"], t["label"], t["totalSec"]), (True, "Fokus", 900))
        t = self.m("POST", "/timer", {"action": "stop"})[1]
        self.assertEqual(t["state"], "idle")
        self.assertEqual(self.m("POST", "/timer", {"action": "boom"})[0], 400)
        self.assertEqual(self.m("POST", "/timer", {"action": "start", "minutes": 9999})[0], 400)

    def test_tool_open(self):
        st, r = self.m("POST", "/tools/github/open")
        self.assertEqual((st, r["ok"], r["label"]), (200, True, "GitHub"))
        if sys.platform == "darwin":
            self.assertIn("/usr/bin/open", self.dry_log())
        core.links_add("Brief", "https://example.com/brief")
        st, r = self.m("POST", "/tools/link-1/open")
        self.assertEqual((st, r["label"]), (200, "Brief"))
        self.assertIn("https://example.com/brief", self.dry_log())
        self.assertEqual(self.m("POST", "/tools/nope/open")[0], 404)
        self.assertEqual(self.m("POST", "/tools/link-9/open")[0], 404)

    def test_event_stream(self):
        s = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        s.sendall(("GET /api/mobile/events?token=%s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n"
                   "Accept: text/event-stream\r\n\r\n" % (self.token, self.port)).encode())
        buf = b""
        deadline = time.time() + 8
        while b"event: hello" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        self.assertIn(b"200 OK", buf)
        self.m("POST", "/pm/send", {"text": "halo"})
        while b"event: pm" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        self.hook_question("Claude needs your permission to use Bash", "permission_prompt")
        while b"event: action" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        core.timer_command("start", 5, "x")
        while b'"timer"' not in buf and time.time() < deadline:
            buf += s.recv(4096)
        s.close()
        self.assertIn(b"event: pm", buf)
        self.assertIn(b"event: action", buf)
        self.assertIn(b'"kind": "pmQuestion"', buf)
        self.assertIn(b"event: home", buf)
        self.assertNotIn(b"event: change", buf)        # the web UI's events stay on /api/events
        st, r, _ = self.request("GET", "/api/mobile/events", token=False)
        self.assertEqual(st, 401)


class AgentsTest(MobileServerTest):
    """Agents and their permission prompts, with a fake herdr (nothing is ever typed outside DRY_RUN's log)."""

    def setUp(self):
        MobileServerTest.setUp(self)
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "herdr", "target": "w1:p1"}})
        self.h = FakeHerdr()
        self.h.panes = [pane("w2:p4"), dict(pane("w2:p5", "working"), terminal_title_stripped="Fix checkout"),
                        {"pane_id": "w2:p6", "workspace_id": "w2", "tab_id": "w2:t1"}]       # a plain shell
        self.h.screens["w2:p4"] = PROCEED
        mobile.RUNNER = self.h
        agents.scan_once(runner=self.h, notify=False)
        self.alert = agents.read_state()["alerts"][0]
        self.pair()

    def keys_sent(self):
        return [l for l in self.dry_log().splitlines() if "send-keys" in l]

    def test_agents_list_and_screen(self):
        st, r = self.m("GET", "/agents")
        self.assertEqual(st, 200)
        self.assertEqual([(a["name"], a["pane"], a["status"], a["workspace"]) for a in r["items"]],
                         [("prog-4", "w2:p4", "blocked", "stack"), ("prog-5", "w2:p5", "working", "stack")])
        self.assertEqual(r["items"][1]["detail"], "Fix checkout")
        self.assertEqual(r["items"][0]["minutes"], 0)
        st, s = self.m("GET", "/agents/prog-4/screen?lines=20")
        self.assertEqual(st, 200)
        self.assertIn("Do you want to proceed?", s["text"])
        self.assertIn(["pane", "read", "w2:p4", "--source", "recent", "--lines", "20"], self.h.calls)
        self.assertEqual(self.m("GET", "/agents/ghost/screen")[0], 404)
        running = self.m("GET", "/home")[1]["running"]
        self.assertEqual([(x["name"], x["status"]) for x in running if x["kind"] == "agent"],
                         [("prog-4", "blocked"), ("prog-5", "working")])

    def test_pm_working_state(self):
        # A tmux session: in DRY_RUN its pane is never probed, so the route does not depend on this machine.
        self.h.panes.append(pane("%5", "working"))
        mobile.reset_cache()
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": "%5", "backend": "tmux", "tab": "pm", "at": core.now_iso(), "event": "Notification"}]})
        self.assertEqual(self.m("POST", "/pm/send", {"text": "kerjakan #3"})[1]["pane"], "%5")
        ms = self.m("GET", "/pm/messages")[1]
        self.assertEqual((ms["pmWorking"], ms["items"][0]["state"]), (True, "working"))

    def test_pm_sessions_status_and_closed_panes(self):
        self.h.panes += [pane("w1:p1", "working", ws="w1"), pane("w1:p2", "done", ws="w1"),
                         pane("w1:p3", "blocked", ws="w1"), {"pane_id": "w1:p4"}]    # p4: a shell, no agent
        mobile.reset_cache()
        # w1:p9 is the newest session but its pane is closed
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": p, "backend": "herdr", "tab": "t" + p[-1], "workspace": "pm", "at": core.now_iso()}
            for p in ("w1:p9", "w1:p1", "w1:p2", "w1:p3", "w1:p4")]})
        items = self.m("GET", "/pm/sessions")[1]["items"]
        self.assertEqual([(x["pane"], x["status"], x["active"]) for x in items],
                         [("w1:p1", "working", True), ("w1:p2", "idle", False), ("w1:p3", "blocked", False),
                          ("w1:p4", "idle", False)])
        self.assertEqual((items[0]["label"], items[0]["workspace"]), ("t1", "pm"))
        self.assertTrue(self.m("GET", "/pm/messages?pane=w1:p1")[1]["pmWorking"])
        self.assertFalse(self.m("GET", "/pm/messages?pane=w1:p2")[1]["pmWorking"])

    def test_pm_sessions_title_and_since(self):
        clock = [1_800_000_000.0]
        mobile.CLOCK = lambda: clock[0]
        self.addCleanup(setattr, mobile, "CLOCK", time.time)
        p1 = dict(pane("w1:p1", "working", ws="w1"), terminal_title_stripped="◐ Data pemesan, bagasi, dan QRIS")
        p2 = dict(pane("w1:p2", "idle", ws="w1"), terminal_title_stripped="✳ claude")          # only the agent name
        p3 = dict(pane("w1:p3", "blocked", ws="w1"), terminal_title_stripped="⠋ " + "x" * 100)
        p4 = dict(pane("w1:p7", "working", ws="w1"), terminal_title_stripped="prog-7")         # herdr agent name
        self.h.panes += [p1, p2, p3, p4, {"pane_id": "w1:p4"}]
        mobile.reset_cache()
        self.write_json("pm-sessions.json", {"sessions": [
            {"pane": p, "backend": "herdr", "tab": "t" + p[-1], "workspace": "pm", "at": core.now_iso()}
            for p in ("w1:p1", "w1:p2", "w1:p3", "w1:p7", "w1:p4")]})

        def sessions():
            return {x["pane"]: x for x in self.m("GET", "/pm/sessions")[1]["items"]}
        iso = lambda ts: datetime.datetime.fromtimestamp(ts).astimezone().isoformat()
        s = sessions()
        self.assertEqual(s["w1:p1"]["title"], "Data pemesan, bagasi, dan QRIS")
        self.assertEqual((s["w1:p2"]["title"], s["w1:p7"]["title"], s["w1:p4"]["title"]), ("", "", ""))
        self.assertEqual(len(s["w1:p3"]["title"]), 80)
        self.assertTrue(s["w1:p3"]["title"].startswith("xxx") and s["w1:p3"]["title"].endswith("…"))
        self.assertEqual((s["w1:p1"]["since"], s["w1:p3"]["since"]), (iso(clock[0]), iso(clock[0])))
        self.assertEqual((s["w1:p2"]["since"], s["w1:p4"]["since"]), (None, None))
        # old fields keep their meaning
        self.assertEqual((s["w1:p1"]["status"], s["w1:p1"]["label"], s["w1:p1"]["workspace"], s["w1:p1"]["active"]),
                         ("working", "t1", "pm", True))
        self.assertEqual(set(s["w1:p1"]), {"pane", "label", "tab", "workspace", "status", "active", "lastAt",
                                           "title", "since"})
        start = clock[0]
        # same status later: `since` stays; a status change restarts it; idle has none
        clock[0] += 600
        self.assertEqual(sessions()["w1:p1"]["since"], iso(start))
        p1["agent_status"], p3["agent_status"] = "blocked", "idle"
        p1["terminal_title_stripped"] = "✳ Data pemesan"
        clock[0] += 60
        s = sessions()
        self.assertEqual((s["w1:p1"]["status"], s["w1:p1"]["since"], s["w1:p1"]["title"]),
                         ("blocked", iso(clock[0]), "Data pemesan"))
        self.assertEqual((s["w1:p3"]["status"], s["w1:p3"]["since"]), ("idle", None))
        p1["agent_status"] = "working"
        clock[0] += 60
        self.assertEqual(sessions()["w1:p1"]["since"], iso(clock[0]))

    def test_permission_action_is_listed(self):
        a = next(x for x in self.m("GET", "/home")[1]["actions"] if x["kind"] == "agentPermission")
        self.assertEqual((a["id"], a["agent"], a["pane"]), ("perm-" + self.alert["id"], "prog-4", "w2:p4"))
        self.assertIn("git push origin feat/x", a["title"])
        self.assertEqual([o["id"] for o in a["options"]], ["allow", "deny"])

    def test_allow_sends_enter_only_while_the_prompt_is_on_screen(self):
        st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": "allow"})
        self.assertEqual((st, r["sent"], r["pane"]), (200, "allow", "w2:p4"))
        self.assertEqual(len(self.keys_sent()), 1)
        self.assertIn("pane send-keys w2:p4 enter", self.keys_sent()[0])
        # the screen was read again right before the key
        self.assertEqual(self.h.calls[-1], ["pane", "read", "w2:p4", "--source", "visible"])

    def test_deny_sends_escape(self):
        st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": "deny"})
        self.assertEqual((st, r["sent"]), (200, "deny"))
        self.assertIn("pane send-keys w2:p4 esc", self.keys_sent()[0])

    def test_no_key_when_the_prompt_is_gone(self):
        self.h.screens["w2:p4"] = "❯ \n  ? for shortcuts\n"       # the agent moved on; the saved alert is stale
        for decision in ("allow", "deny"):
            st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": decision})
            self.assertEqual((st, r["error"]), (409, "not_detected"))
        self.assertEqual(self.keys_sent(), [])

    def test_no_enter_when_yes_is_not_the_highlighted_option(self):
        self.h.screens["w2:p4"] = PROCEED.replace(" ❯ 1. Yes", "   1. Yes").replace("   3. No,", " ❯ 3. No,")
        self.assertEqual(agents.classify(self.h.screens["w2:p4"])["selected"], 2)
        st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": "allow"})
        self.assertEqual((st, r["error"]), (409, "not_detected"))
        self.assertEqual(self.keys_sent(), [])

    def test_no_key_when_the_pane_cannot_be_read_or_the_alert_is_unknown(self):
        st, r = self.m("POST", "/actions/perm-000000000000/answer", {"decision": "allow"})
        self.assertEqual((st, r["error"]), (409, "gone"))
        st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": "maybe"})
        self.assertEqual(st, 400)
        mobile.RUNNER = None            # dry run: herdr is not called, so the screen cannot be checked
        st, r = self.m("POST", "/actions/perm-%s/answer" % self.alert["id"], {"decision": "allow"})
        self.assertEqual((st, r["error"]), (409, "not_detected"))
        self.assertEqual(self.keys_sent(), [])

    def test_new_permission_prompt_is_an_action_event(self):
        known = set()
        self.assertEqual([e[1]["id"] for e in mobile.new_permission_actions(known)], ["perm-" + self.alert["id"]])
        self.assertEqual(mobile.new_permission_actions(known), [])


class HelpersTest(DataDirTest):
    def test_tailscale_range(self):
        self.assertTrue(mobile._is_tailscale("100.64.0.1"))
        self.assertTrue(mobile._is_tailscale("100.127.255.254"))
        for ip in ("100.63.0.1", "100.128.0.1", "192.168.1.5", "10.0.0.1", "", "100.64.1"):
            self.assertFalse(mobile._is_tailscale(ip), ip)
        os.environ["DESKWIDGETS_TAILSCALE_IP"] = "100.70.1.2"
        try:
            self.assertEqual(mobile.tailscale_ip(), "100.70.1.2")
        finally:
            os.environ.pop("DESKWIDGETS_TAILSCALE_IP")

    def test_translate_events(self):
        self.assertEqual(mobile.translate("change", {"topics": ["messages"]}), [("pm", {})])
        self.assertEqual(mobile.translate("change", {"topics": ["audit", "notes"]}), [("home", {"topics": ["audit"]})])
        self.assertEqual(mobile.translate("change", {"topics": ["notes"]}), [])
        self.assertEqual(mobile.translate("notify", {"title": "x"}), [])
        ev = mobile.translate("pmdialog", {"open": True, "id": "abc", "message": "Lanjut?"})
        self.assertEqual(ev, [("action", {"id": "dlg-abc", "kind": "pmQuestion", "title": "Lanjut?"})])
        ev = mobile.translate("pmdialog", {"open": True, "id": "abc", "message": "Lanjut?", "pane": "w1:p1"})
        self.assertEqual(ev[0][1]["pane"], "w1:p1")

    def test_server_info_of_a_dead_process_is_ignored(self):
        self.write_json("mobile-server.json", {"host": "100.70.1.2", "port": 47900, "pid": os.getpid(), "lan": [],
                                               "tailscale": "100.70.1.2", "fp": "ab" * 32})
        self.assertEqual(mobile.server_info()["port"], 47900)
        p = mobile.pair_start()
        self.assertEqual((p["host"], p["port"], p["serverRunning"]), ("100.70.1.2", 47900, True))
        if os.name == "posix":
            child = subprocess.Popen([sys.executable, "-c", "pass"])
            child.wait()
            self.write_json("mobile-server.json", {"host": "100.70.1.2", "port": 47900, "pid": child.pid})
            self.assertIsNone(mobile.server_info())

    def test_qr(self):
        m = qr.matrix("deskwidgets://pair?host=100.101.102.103&port=47823&code=123456&name=MacBook%20Fairuz")
        self.assertEqual(len(m), 37)                 # version 5
        self.assertTrue(all(len(row) == 37 for row in m))
        # finder patterns in three corners, timing pattern, dark module
        for x0, y0 in ((0, 0), (30, 0), (0, 30)):
            self.assertTrue(all(m[y0][x0 + i] and m[y0 + 6][x0 + i] and m[y0 + i][x0] and m[y0 + i][x0 + 6] for i in range(7)))
            self.assertTrue(all(m[y0 + 2 + j][x0 + 2 + i] for i in range(3) for j in range(3)))
            self.assertFalse(any(m[y0 + 1][x0 + 1 + i] for i in range(5)))
        self.assertEqual([m[6][i] for i in range(8, 29)], [i % 2 == 0 for i in range(8, 29)])
        self.assertTrue(m[29][8])
        self.assertEqual(len(qr.matrix("hi")), 21)
        self.assertEqual(len(qr.matrix("x" * 134)), 41)
        self.assertEqual(len(qr.matrix("x" * 135)), 45)        # version 7: alignment grid + version information
        self.assertEqual(len(qr.matrix("x" * 230)), 53)
        self.assertIsNone(qr.matrix("x" * 231))
        self.assertEqual(qr.terminal("x" * 231), [])
        lines = qr.terminal("hi")
        self.assertEqual((len(lines), len(lines[0])), (13, 25))

    def test_qr_reed_solomon_known_vector(self):
        # ISO/IEC 18004 Annex I ("01234567", version 1-M): 16 data codewords → these 10 error correction codewords.
        data = [0x10, 0x20, 0x0C, 0x56, 0x61, 0x80, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11, 0xEC, 0x11]
        self.assertEqual(qr._rs(data, 10), [0xA5, 0x24, 0xD4, 0xC1, 0xED, 0x36, 0xC7, 0x87, 0x2C, 0x55])


class CliTest(DataDirTest):
    def run_cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ, DESKWIDGETS_TAILSCALE_IP="100.101.102.103",
                                    DESKWIDGETS_LAN_IP="192.168.7.20"))
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def test_pair_devices_revoke(self):
        code, out, err = self.run_cli("mobile", "pair")
        self.assertEqual(code, 0, err)
        self.assertIn("deskwidgets://pair?host=192.168.7.20&port=47823&code=", out)
        self.assertIn("&fp=", out)
        self.assertIn("Sidik  : ", out)
        self.assertIn("█", out)                         # the QR code
        self.assertIn("deskctl serve --mobile", err)         # server is not running
        saved = self.read_json("mobile-pairing.json")["code"]
        self.assertIn("Kode   : %s %s" % (saved[:3], saved[3:]), out)
        code, out, _ = self.run_cli("mobile", "pair", "--json")
        p = json.loads(out)
        r = mobile.pair(p["code"], "Pixel 9", "android")
        code, out, _ = self.run_cli("mobile", "devices")
        self.assertIn(r["deviceId"], out)
        self.assertIn("Pixel 9", out)
        self.assertNotIn("tokenHash", self.run_cli("mobile", "devices", "--json")[1])
        code, out, _ = self.run_cli("mobile", "revoke", r["deviceId"])
        self.assertEqual(code, 0)
        self.assertIsNone(mobile.authenticate(r["deviceToken"]))
        self.assertNotEqual(self.run_cli("mobile", "revoke", "nope")[0], 0)
        self.assertEqual(self.run_cli("mobile")[0], 2)
        code, out, _ = self.run_cli("mobile", "voice")
        self.assertIn("mode suara : device (notConfigured", out)


if __name__ == "__main__":
    unittest.main()
