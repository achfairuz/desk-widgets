import json
import os
import socket
import time
import unittest

from helpers import ServerTest

PNG = (b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
       b"\x00\x00\x00\rIDATx\x9cc\xf8\x0f\x00\x00\x01\x01\x00\x05\x18\xd8N\x00\x00\x00\x00IEND\xaeB`\x82")


class AuthTest(ServerTest):
    def test_health_needs_no_token(self):
        st, obj, _ = self.request("GET", "/api/health", token=False)
        self.assertEqual(st, 200)
        self.assertTrue(obj["ok"])
        self.assertIn("version", obj)

    def test_api_requires_token(self):
        st, obj, _ = self.request("GET", "/api/state", token=False)
        self.assertEqual(st, 401)
        st, _, _ = self.request("GET", "/api/state", token="wrong")
        self.assertEqual(st, 401)
        st, obj, _ = self.request("GET", "/api/state")
        self.assertEqual(st, 200)
        self.assertTrue(obj["ok"])

    def test_query_token_only_for_events_and_images(self):
        st, _, _ = self.request("GET", "/api/state?token=test-token-123", token=False)
        self.assertEqual(st, 401)
        st, _, _ = self.request("GET", "/api/images/nope.png?token=test-token-123", token=False)
        self.assertEqual(st, 404)  # authorised, just missing

    def test_post_without_token_is_refused(self):
        st, _, _ = self.request("POST", "/api/timer", {"action": "start", "minutes": 5}, token=False)
        self.assertEqual(st, 401)
        self.assertFalse(os.path.exists(os.path.join(self.home, "timer-command.json")))

    def test_static_page_has_no_secret(self):
        st, body, r = self.request("GET", "/", token=False)
        self.assertEqual(st, 200)
        self.assertNotIn(b"test-token-123", body)
        self.assertIn("default-src 'self'", r.getheader("Content-Security-Policy"))

    def test_static_path_traversal(self):
        for p in ("/../deskctl", "/%2e%2e/deskctl", "/web/../../deskctl", "/.git/config"):
            st, _, _ = self.request("GET", p, token=False)
            self.assertEqual(st, 404, p)


class HostOriginTest(ServerTest):
    def test_bad_host_rejected(self):
        for host in ("evil.example", "evil.example:%d" % self.port, "127.0.0.1:1"):
            st, _, _ = self.request("GET", "/api/health", token=False, headers={"Host": host})
            self.assertEqual(st, 403, host)
            st, _, _ = self.request("GET", "/", token=False, headers={"Host": host})
            self.assertEqual(st, 403, host)

    def test_localhost_names_allowed(self):
        for host in ("localhost:%d" % self.port, "127.0.0.1:%d" % self.port):
            st, _, _ = self.request("GET", "/api/health", token=False, headers={"Host": host})
            self.assertEqual(st, 200, host)

    def test_foreign_origin_rejected(self):
        st, _, _ = self.request("POST", "/api/timer", {"action": "pause"},
                                headers={"Origin": "http://evil.example"})
        self.assertEqual(st, 403)
        st, _, _ = self.request("POST", "/api/timer", {"action": "pause"},
                                headers={"Origin": "http://127.0.0.1:%d" % self.port})
        self.assertEqual(st, 200)
        st, _, r = self.request("GET", "/api/health", token=False, headers={"Origin": "tauri://localhost"})
        self.assertEqual(st, 200)
        self.assertEqual(r.getheader("Access-Control-Allow-Origin"), "tauri://localhost")

    def test_cross_site_fetch_rejected(self):
        st, _, _ = self.request("GET", "/api/state", headers={"Sec-Fetch-Site": "cross-site"})
        self.assertEqual(st, 403)

    def test_json_content_type_required(self):
        st, _, _ = self.request("POST", "/api/timer", raw=b'{"action":"pause"}', ctype="text/plain")
        self.assertEqual(st, 415)


class EndpointTest(ServerTest):
    def setUp(self):
        ServerTest.setUp(self)
        self.init_audit()

    def test_state(self):
        st, s, _ = self.request("GET", "/api/state")
        self.assertEqual(st, 200)
        for k in ("widgets", "config", "backend", "audit", "timer", "notes", "schedule", "messages", "history", "dialog"):
            self.assertIn(k, s)
        ids = [w["id"] for w in s["widgets"] if w["visible"]]
        self.assertIn("audit", ids)
        self.assertNotIn("emulator", ids)
        item2 = [i for i in s["audit"]["items"] if i["id"] == "2"][0]
        self.assertEqual(item2["prs"], [{"key": "my-app#12", "label": "app #12",
                                         "url": "https://github.com/my-org/my-app/pull/12"}])

    def test_profile_keys_do_not_break_the_web_ui(self):
        # profile.name / widgets.byProfile belong to the native macOS app; the web UI keeps using widgets.enabled.
        c = self.read_json("config.json") if os.path.exists(os.path.join(self.home, "config.json")) else {"version": 2}
        c.update({"profile": {"name": "marketing"}, "moodboard": {"dir": "/tmp/mood"},
                  "widgets": {"enabled": ["audit", "notes", "prompt"], "byProfile": {"marketing": ["audit", "links", "kpi"]}}})
        self.write_json("config.json", c)
        st, s, _ = self.request("GET", "/api/state")
        self.assertEqual(st, 200)
        self.assertEqual(s["config"]["widgets"], ["audit", "notes", "prompt"])
        st, obj, _ = self.request("POST", "/api/config", {"key": "widgets.enabled", "value": ["audit", "timer"]})
        self.assertEqual(st, 200)
        saved = self.read_json("config.json")
        self.assertEqual(saved["widgets"], {"enabled": ["audit", "timer"], "byProfile": {"marketing": ["audit", "links", "kpi"]}})
        self.assertEqual(saved["profile"], {"name": "marketing"})
        st, obj, _ = self.request("POST", "/api/config", {"key": "widgets.enabled", "value": ["links"]})
        self.assertEqual(st, 400)

    def test_widgets_enabled_respected(self):
        st, obj, _ = self.request("POST", "/api/config", {"key": "widgets.enabled", "value": ["audit", "notes"]})
        self.assertEqual(st, 200)
        vis = [w["id"] for w in obj["widgets"] if w["visible"]]
        # "agents" is switched by agents.enabled (default on), not by widgets.enabled.
        self.assertEqual(vis, ["audit", "notes", "agents"])
        self.assertEqual(self.read_json("config.json")["widgets"]["enabled"], ["audit", "notes"])
        c = self.read_json("config.json")
        c["agents"] = {"enabled": False}
        self.write_json("config.json", c)
        st, obj, _ = self.request("GET", "/api/state")
        self.assertEqual([w["id"] for w in obj["widgets"] if w["visible"]], ["audit", "notes"])

    def test_config_limited_keys(self):
        st, obj, _ = self.request("POST", "/api/config", {"key": "pm.acceptAllSessions", "value": True})
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/config", {"key": "terminal.backend", "value": "bash -c"})
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/config", {"key": "terminal.backend", "value": "clipboard"})
        self.assertEqual(st, 200)
        self.assertEqual(obj["config"]["backend"], "clipboard")
        st, obj, _ = self.request("POST", "/api/config", {"key": "repos", "value": [
            {"owner": "org-a", "name": "repo-one", "label": "one"}, {"owner": "org-b", "name": "repo-two"}]})
        self.assertEqual(st, 200)
        self.assertEqual([r["label"] for r in obj["config"]["repos"]], ["one", "repo-two"])
        st, obj, _ = self.request("POST", "/api/config", {"key": "repos", "value": [{"owner": "a b", "name": "x"}]})
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/config", {"key": "prompt.templates",
                                                          "value": [{"label": "Ship it"}, {"label": "Q", "text": "Status?"}]})
        self.assertEqual(st, 200)
        self.assertEqual(obj["config"]["templates"], [{"label": "Ship it", "text": "Ship it"},
                                                      {"label": "Q", "text": "Status?"}])

    def test_theme_name(self):
        st, obj, _ = self.request("GET", "/api/config")
        self.assertEqual(st, 200)
        self.assertEqual(obj["theme"], "")
        cfg = self.read_json("config.json")
        cfg["theme"] = {"wallpaperDir": "~/Pictures/walls"}
        with open(os.path.join(self.home, "config.json"), "w") as f:
            json.dump(cfg, f)
        for name in ("comic", "anime", "pastel", "dark", "light", "auto"):
            st, obj, _ = self.request("POST", "/api/config", {"key": "theme.name", "value": name})
            self.assertEqual(st, 200, name)
            self.assertEqual(obj["config"]["theme"], name)
        saved = self.read_json("config.json")["theme"]
        self.assertEqual(saved, {"wallpaperDir": "~/Pictures/walls", "name": "auto"})
        for bad in ("neon", "", None, ["comic"], "../comic"):
            st, _, _ = self.request("POST", "/api/config", {"key": "theme.name", "value": bad})
            self.assertEqual(st, 400, bad)
        st, _, _ = self.request("POST", "/api/config", {"key": "theme.wallpaperDir", "value": "/etc"})
        self.assertEqual(st, 400)
        # an unknown value written by hand is ignored by the UI, not echoed
        cfg = self.read_json("config.json")
        cfg["theme"]["name"] = "<script>"
        with open(os.path.join(self.home, "config.json"), "w") as f:
            json.dump(cfg, f)
        st, obj, _ = self.request("GET", "/api/state")
        self.assertEqual(obj["config"]["theme"], "")

    def test_audit_flow(self):
        st, obj, _ = self.request("POST", "/api/audit", {"area": "Web", "task": "New page", "priority": "rendah",
                                                         "estimate": "1j30", "note": "n"})
        self.assertEqual(st, 200, obj)
        self.assertEqual(obj["item"]["id"], "3")
        self.assertEqual(obj["item"]["estimateMin"], 90)
        st, obj, _ = self.request("POST", "/api/audit/3/start", {})
        self.assertEqual(st, 200, obj)
        self.assertEqual(obj["item"]["status"], "berjalan")
        timer = self.read_json("timer-command.json")
        self.assertEqual((timer["action"], timer["minutes"], timer["label"]), ("start", 90, "#3 New page"))
        st, obj, _ = self.request("POST", "/api/audit/3/review", {"pr": "web#7"})
        self.assertEqual(obj["item"]["pr"], "site#7")
        st, obj, _ = self.request("POST", "/api/audit/3/revise", {"note": "copy", "minutes": 10})
        self.assertEqual((obj["item"]["status"], obj["item"]["revisions"]), ("revisi", 1))
        st, obj, _ = self.request("POST", "/api/audit/3/hold", {"reason": "prioritas lain"})
        self.assertEqual((obj["item"]["status"], obj["item"]["holdFrom"]), ("hold", "revisi"))
        st, obj, _ = self.request("POST", "/api/audit/3/resume", {})
        self.assertEqual(obj["item"]["status"], "revisi")
        st, obj, _ = self.request("POST", "/api/audit/3/waitpr", {"note": "siap PR"})
        self.assertEqual(obj["item"]["status"], "menunggu-pr")
        st, obj, _ = self.request("POST", "/api/audit/3/done", {})
        self.assertEqual(obj["item"]["status"], "selesai")
        st, obj, _ = self.request("POST", "/api/audit/1/cancel", {"reason": "dropped"})
        self.assertEqual(obj["item"]["status"], "dibatalkan")
        st, obj, _ = self.request("POST", "/api/audit/1/cancel", {"reason": "again"})
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/audit/2/set", {"field": "note", "value": "hello"})
        self.assertEqual(obj["item"]["note"], "hello")
        st, obj, _ = self.request("POST", "/api/audit/99/start", {})
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/audit", {"area": "x", "task": "y", "priority": "Urgent", "estimate": "5"})
        self.assertEqual(st, 400)
        kinds = [h["kind"] for h in [i for i in self.read_json("audit.json")["items"] if i["id"] == "3"][0]["history"]]
        self.assertEqual(kinds, ["mulai", "review", "revisi", "hold", "lanjut", "menunggu-pr", "selesai"])
        keys = [e["key"] for e in self.read_json("schedule.json")["events"]]
        self.assertIn("audit-3", keys)
        self.assertIn("review-3-1", keys)

    def test_notes(self):
        st, n, _ = self.request("GET", "/api/notes")
        self.assertEqual((n["text"], n["readOnly"]), ("", False))
        st, n, _ = self.request("PUT", "/api/notes", {"date": n["date"], "text": "hello\n", "baseline": ""})
        self.assertEqual(st, 200)
        # another writer appends meanwhile (e.g. deskctl note, or an editor that writes CRLF);
        # the web edit keeps that line and the file stays "\n"-only
        p = os.path.join(self.home, "notes", n["date"] + ".txt")
        with open(p, "a", encoding="utf-8", newline="") as f:
            f.write("10:00 from cli\r\n")
        st, n2, _ = self.request("PUT", "/api/notes", {"date": n["date"], "text": "hello world\n", "baseline": "hello\n"})
        self.assertEqual(n2["text"], "hello world\n10:00 from cli\n")
        with open(p, encoding="utf-8", newline="") as f:
            self.assertEqual(f.read(), "hello world\n10:00 from cli\n")
        st, d, _ = self.request("GET", "/api/notes/dates")
        self.assertIn(n["date"], d["dates"])
        st, old, _ = self.request("GET", "/api/notes?date=2020-01-01")
        self.assertTrue(old["readOnly"])
        st, _, _ = self.request("PUT", "/api/notes", {"date": "2020-01-01", "text": "x"})
        self.assertEqual(st, 400)
        st, _, _ = self.request("GET", "/api/notes?date=../../etc")
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/notes/append", {"text": "quick"})
        self.assertTrue(obj["log"][0].startswith("catatan: "))

    def test_timer(self):
        st, obj, _ = self.request("POST", "/api/timer", {"action": "start", "minutes": 5, "label": "Focus"})
        self.assertEqual(obj["timer"]["state"], "running")
        self.assertAlmostEqual(obj["timer"]["remainingSec"], 300, delta=2)
        st, obj, _ = self.request("POST", "/api/timer", {"action": "pause"})
        self.assertEqual(obj["timer"]["state"], "paused")
        st, obj, _ = self.request("POST", "/api/timer", {"action": "reset", "minutes": 10})
        self.assertEqual((obj["timer"]["state"], obj["timer"]["totalSec"]), ("idle", 600))
        self.assertEqual(self.read_json("timer-command.json")["action"], "reset")
        st, _, _ = self.request("POST", "/api/timer", {"action": "explode"})
        self.assertEqual(st, 400)
        st, _, _ = self.request("POST", "/api/timer", {"action": "start", "minutes": 9999})
        self.assertEqual(st, 400)

    def test_schedule(self):
        st, obj, _ = self.request("POST", "/api/schedule", {"title": "Standup", "time": "09:30", "minutes": 15})
        self.assertEqual(st, 200, obj)
        key = obj["key"]
        st, s, _ = self.request("GET", "/api/schedule")
        self.assertEqual([e["title"] for e in s["events"]], ["Standup"])
        st, _, _ = self.request("DELETE", "/api/schedule/" + key)
        st, s, _ = self.request("GET", "/api/schedule")
        self.assertEqual(s["events"], [])
        st, _, _ = self.request("POST", "/api/schedule", {"title": "x", "time": "99:99", "minutes": 5})
        self.assertEqual(st, 400)

    def test_prompt_with_image_dry_run(self):
        st, img, _ = self.request("POST", "/api/prompt/images", raw=PNG, ctype="image/png")
        self.assertEqual(st, 200, img)
        self.assertTrue(img["name"].endswith(".png"))
        st, _, _ = self.request("POST", "/api/prompt/images", raw=b"<svg/>", ctype="image/svg+xml")
        self.assertEqual(st, 400)
        st, obj, _ = self.request("POST", "/api/prompt", {"text": "two\nlines $(rm -rf /)", "item": "2",
                                                          "images": [img["name"]]})
        self.assertEqual(st, 200, obj)
        self.assertEqual(obj["entry"]["status"], "dry-run")
        log = open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8").read()
        self.assertIn("load-buffer", log)
        self.assertIn("[Widget Audit #2] two", log)
        self.assertIn("[gambar] ", log)
        hist = self.read_json("prompt-history.json")
        self.assertEqual(hist[0]["item"], "2")
        self.assertRegex(hist[0]["date"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertRegex(hist[0]["id"], r"^[0-9A-F-]{36}$")
        st, body, r = self.request("GET", "/api/images/" + img["name"], token=False)
        self.assertEqual(st, 401)
        st, body, r = self.request("GET", "/api/images/%s?token=test-token-123" % img["name"], token=False)
        self.assertEqual((st, body), (200, PNG))
        st, _, _ = self.request("POST", "/api/prompt", {"text": "x", "images": ["../config.json"]})
        self.assertEqual(st, 400)
        st, _, _ = self.request("POST", "/api/prompt", {"text": "  "})
        self.assertEqual(st, 400)

    def test_messages(self):
        st, obj, _ = self.request("POST", "/api/messages/reply", {"text": "Done", "item": "#2"})
        self.assertEqual(st, 200)
        st, obj, _ = self.request("POST", "/api/messages/notify", {"title": "PR open", "body": "b", "url": "https://x"})
        st, m, _ = self.request("GET", "/api/messages")
        self.assertEqual([x.get("kind") for x in m["messages"]], ["reply", None])
        self.assertEqual(m["messages"][0]["item"], "2")

    def test_dialog_from_hook_answer_only_on_request(self):
        from deskwidgets import core
        os.environ["DESKWIDGETS_ROLE"] = "pm"
        core.hook(json.dumps({"hook_event_name": "Notification", "session_id": "s1", "cwd": "/tmp",
                              "message": "Claude needs your permission to use Bash"}))
        st, d, _ = self.request("GET", "/api/dialog")
        dlg = d["dialog"]
        # No pane to read: the event alone does not say what is asked (AskUserQuestion sends permission_prompt
        # too), so the popup is neutral and nothing can be sent from it.
        self.assertEqual((dlg["kind"], dlg["fallback"], dlg["options"], dlg["answerInTerminal"]),
                         ("permission", True, [], True))
        st, obj, _ = self.request("POST", "/api/dialog/answer", {"id": "other", "action": "allow"})
        self.assertEqual(st, 409)
        for action in ("allow", "cancel", "choose"):
            st, obj, _ = self.request("POST", "/api/dialog/answer", {"id": dlg["id"], "action": action, "option": 1})
            self.assertEqual(st, 400, action)
        # nothing was sent
        self.assertFalse(os.path.exists(os.path.join(self.home, "prompt-dryrun.log")))

    def test_dialog_question_from_the_pane_screen(self):
        from deskwidgets import core
        from test_agents import ASK4
        self.write_json("pm-hook-event.json", {"events": [
            {"id": "q1", "at": core.now_iso(), "type": "permission_prompt", "message": "Claude needs your permission",
             "cwd": "/tmp", "pane": "%40", "paneBackend": "tmux", "tab": "bug-2"}]})
        real_read = core.read_pane_screen
        core.read_pane_screen = lambda o, c=None: ASK4
        self.addCleanup(setattr, core, "read_pane_screen", real_read)
        st, d, _ = self.request("GET", "/api/dialog")
        dlg = d["dialog"]
        self.assertEqual((dlg["kind"], dlg["question"], dlg["pane"]), ("question", "Ke lingkungan mana build ini di-deploy?", "%40"))
        self.assertEqual(len(dlg["options"]), 4)
        st, obj, _ = self.request("POST", "/api/dialog/answer", {"id": "q1", "action": "allow"})
        self.assertEqual(st, 400)                                         # not a permission prompt
        st, obj, _ = self.request("POST", "/api/dialog/answer", {"id": "q1", "action": "choose", "option": 4})
        self.assertEqual(st, 400)                                         # "Type something" takes text
        st, obj, _ = self.request("POST", "/api/dialog/answer", {"id": "q1", "action": "choose", "option": 2})
        self.assertEqual(st, 200, obj)
        log = open(os.path.join(self.home, "prompt-dryrun.log"), encoding="utf-8").read()
        self.assertEqual(log.count("send-keys -t %40 Down"), 1)
        self.assertIn("send-keys -t %40 Enter", log)
        self.assertNotIn("pm:0.0", log)

    def test_unknown_endpoint(self):
        st, _, _ = self.request("GET", "/api/nope")
        self.assertEqual(st, 404)


class SSETest(ServerTest):
    def test_change_and_notify_events(self):
        s = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        s.sendall(("GET /api/events?token=test-token-123 HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n"
                   "Accept: text/event-stream\r\n\r\n" % self.port).encode())
        buf = b""
        deadline = time.time() + 5
        while b"event: hello" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        self.assertIn(b"200 OK", buf)
        self.assertIn(b"text/event-stream", buf)
        from deskwidgets import core
        core.notify("Build passed", "all green", "2")
        while b"Build passed" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        s.close()
        self.assertIn(b"event: change", buf)
        self.assertIn(b'"messages"', buf)
        self.assertIn(b"event: notify", buf)
        self.assertIn(b"PM \xc2\xb7 Build passed #2", buf)

    def test_pmdialog_event(self):
        s = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        s.sendall(("GET /api/events?token=test-token-123 HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n\r\n" % self.port).encode())
        buf = b""
        deadline = time.time() + 5
        while b"event: hello" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        from deskwidgets import core
        os.environ["DESKWIDGETS_ROLE"] = "pm"
        core.hook(json.dumps({"hook_event_name": "Notification", "message": "Claude needs your permission"}))
        while b"event: pmdialog" not in buf and time.time() < deadline:
            buf += s.recv(4096)
        core.hook(json.dumps({"hook_event_name": "Stop"}), clear=True)
        while b'"open": false' not in buf and time.time() < deadline:
            buf += s.recv(4096)
        s.close()
        self.assertIn(b'event: pmdialog\ndata: {"open": true', buf)
        self.assertIn(b'"open": false', buf)
        self.assertIn(b'"dialog"', buf)

    def test_events_need_token(self):
        st, _, _ = self.request("GET", "/api/events", token=False)
        self.assertEqual(st, 401)


if __name__ == "__main__":
    unittest.main()
