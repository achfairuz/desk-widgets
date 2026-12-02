import json
import os
import subprocess
import sys
import unittest

from helpers import DESKCTL, DataDirTest, ServerTest

from deskwidgets import backends, conflicts, core


def pr(mergeable, ms, state="open", merged=False):
    return {"mergeable": mergeable, "mergeable_state": ms, "state": state, "merged": merged}


class FakeGh(object):
    """Stands in for backends.run: answers `gh api repos/<o>/<r>/pulls/<n>` from a dict."""

    def __init__(self, answers, status=0, err=""):
        self.answers = answers
        self.status = status
        self.err = err
        self.calls = []

    def __call__(self, cmd, timeout):
        assert cmd.args[0] == "api" and cmd.args[2] == "--jq", cmd.args
        path = cmd.args[1]
        self.calls.append(path)
        if self.status:
            return self.status, "", self.err
        if path not in self.answers:
            return 1, "", "gh: Not Found (HTTP 404)"
        return 0, json.dumps(self.answers[path]), ""


APP = "repos/my-org/my-app/pulls/"
SITE = "repos/other-org/site/pulls/"


class ClassifyTest(unittest.TestCase):
    def test_states(self):
        self.assertEqual(conflicts.classify(pr(False, "dirty"))["state"], "conflict")
        self.assertEqual(conflicts.classify(pr(None, "dirty"))["state"], "conflict")
        self.assertEqual(conflicts.classify(pr(True, "clean"))["state"], "clean")
        self.assertEqual(conflicts.classify(pr(True, "blocked"))["state"], "clean")
        self.assertEqual(conflicts.classify(pr(None, "unknown"))["state"], "unknown")
        self.assertEqual(conflicts.classify(pr(None, "unknown", "closed", True))["state"], "merged")
        self.assertEqual(conflicts.classify(pr(False, "dirty", "closed"))["state"], "closed")
        self.assertEqual(conflicts.classify(None)["state"], "unknown")

    def test_auth_problem(self):
        self.assertTrue(conflicts.auth_problem(4, "", "To get started with GitHub CLI, please run:  gh auth login"))
        self.assertTrue(conflicts.auth_problem(1, "", "HTTP 401: Bad credentials"))
        self.assertIsNone(conflicts.auth_problem(1, "", "gh: Not Found (HTTP 404)"))


class ConflictsBase(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        self.init_audit()
        d = self.read_json("audit.json")
        d["items"] += [
            {"id": "3", "task": "Waiting", "status": "menunggu-pr", "pr": "web#7"},
            {"id": "4", "task": "Waiting, no PR yet", "status": "menunggu-pr"},
            {"id": "5", "task": "Done", "status": "selesai", "pr": "app#13"},
            {"id": "6", "task": "Two PRs", "status": "review", "pr": "app#14, other-org/site#8"},
        ]
        self.write_json("audit.json", d)
        self.notified = []
        self._orig_notify = backends.notify_os
        backends.notify_os = lambda t, b, os_level=True: self.notified.append((t, b))

    def tearDown(self):
        backends.notify_os = self._orig_notify
        DataDirTest.tearDown(self)

    def notes(self):
        p = core.notes_file(core.today_str())
        if not os.path.exists(p):
            return ""
        with open(p, encoding="utf-8") as f:
            return f.read()



class ConflictsTest(ConflictsBase):
    def test_targets(self):
        c = core.load_config()
        t = conflicts.targets(c, core.audit_read()["items"])
        self.assertEqual([(x["item"], x["pr"], x["owner"], x["repo"], x["number"]) for x in t], [
            ("2", "my-app#12", "my-org", "my-app", "12"),
            ("3", "site#7", "other-org", "site", "7"),
            ("6", "my-app#14", "my-org", "my-app", "14"),
            ("6", "site#8", "other-org", "site", "8"),
        ])

    def test_dirty_clean_null_merged(self):
        gh = FakeGh({APP + "12": pr(False, "dirty"), SITE + "7": pr(True, "clean"),
                     APP + "14": pr(None, "unknown"), SITE + "8": pr(None, "unknown", "closed", True)})
        r = conflicts.check_once(runner=gh)
        by = {(e["item"], e["pr"]): e for e in r["state"]["prs"]}
        self.assertEqual(by[("2", "my-app#12")]["state"], "conflict")
        self.assertEqual(by[("3", "site#7")]["state"], "clean")
        self.assertEqual(by[("6", "my-app#14")]["state"], "unknown")
        self.assertEqual(by[("6", "site#8")]["state"], "merged")
        self.assertIsNone(r["state"]["problem"])
        self.assertEqual([e["pr"] for e in r["fresh"]], ["my-app#12"])
        self.assertEqual(len(self.notified), 1)
        self.assertIn("#2 PR my-app#12", self.notified[0][1])
        self.assertIn("#2 PR my-app#12 konflik", self.notes())
        # Saved to the state file and shown on the audit view.
        self.assertEqual(len(self.read_json("pr-conflicts.json")["prs"]), 4)
        bad = conflicts.conflicts_by_item(conflicts.read_state(), core.load_config(), core.audit_read()["items"])
        self.assertEqual(bad, {"2": ["my-app#12"]})

    def test_notify_once_then_again_after_clean(self):
        gh = FakeGh({APP + "12": pr(False, "dirty")})
        conflicts.check_once(runner=gh)
        since = conflicts.read_state()["prs"][0]["since"]
        r = conflicts.check_once(runner=gh)
        self.assertEqual(r["fresh"], [])
        self.assertEqual(len(self.notified), 1)
        self.assertEqual(self.notes().count("konflik"), 1)
        e = next(x for x in r["state"]["prs"] if x["pr"] == "my-app#12")
        self.assertEqual(e["since"], since)
        # Clean again → badge gone; conflicting later → notified again.
        gh.answers[APP + "12"] = pr(True, "clean")
        r = conflicts.check_once(runner=gh)
        self.assertEqual(conflicts.conflicts_by_item(r["state"], core.load_config(), core.audit_read()["items"]), {})
        gh.answers[APP + "12"] = pr(False, "dirty")
        r = conflicts.check_once(runner=gh)
        self.assertEqual(len(r["fresh"]), 1)
        self.assertEqual(len(self.notified), 2)

    def test_null_keeps_previous_state(self):
        gh = FakeGh({APP + "12": pr(False, "dirty")})
        conflicts.check_once(runner=gh)
        gh.answers[APP + "12"] = pr(None, "unknown")
        r = conflicts.check_once(runner=gh)
        e = next(x for x in r["state"]["prs"] if x["pr"] == "my-app#12")
        self.assertEqual(e["state"], "conflict")
        self.assertEqual(r["fresh"], [])
        # A failing request (404, network) keeps it too, with the error.
        del gh.answers[APP + "12"]
        r = conflicts.check_once(runner=gh)
        e = next(x for x in r["state"]["prs"] if x["pr"] == "my-app#12")
        self.assertEqual(e["state"], "conflict")
        self.assertIn("404", e["error"])

    def test_gone_when_merged_closed_or_task_done(self):
        gh = FakeGh({APP + "12": pr(False, "dirty"), SITE + "7": pr(False, "dirty")})
        conflicts.check_once(runner=gh)
        self.assertEqual(set(conflicts.conflicts_by_item(conflicts.read_state(), core.load_config(),
                                                         core.audit_read()["items"])), {"2", "3"})
        gh.answers[APP + "12"] = pr(None, "unknown", "closed", True)
        d = self.read_json("audit.json")
        next(i for i in d["items"] if i["id"] == "3")["status"] = "selesai"
        self.write_json("audit.json", d)
        # Badge hides from the audit view at once (status), before the next check.
        self.assertNotIn("3", conflicts.conflicts_by_item(conflicts.read_state(), core.load_config(),
                                                          core.audit_read()["items"]))
        r = conflicts.check_once(runner=gh)
        self.assertEqual(conflicts.conflicts_by_item(r["state"], core.load_config(), core.audit_read()["items"]), {})
        self.assertFalse(any(e["item"] == "3" for e in r["state"]["prs"]))

    def test_no_auth_hides_badges(self):
        conflicts.check_once(runner=FakeGh({APP + "12": pr(False, "dirty")}))
        gh = FakeGh({}, status=4, err="To get started with GitHub CLI, please run:  gh auth login")
        r = conflicts.check_once(runner=gh)
        self.assertEqual(r["state"]["prs"], [])
        self.assertIn("gh auth login", r["state"]["problem"])
        self.assertEqual(len(gh.calls), 1)   # stops after the first auth error

    def test_no_gh(self):
        c = core.load_config()
        c["conflicts"] = {"ghPath": os.path.join(self.home, "missing-gh")}
        core.save_config(c)
        os.environ.pop("DESKWIDGETS_DRY_RUN")
        try:
            r = conflicts.check_once()
        finally:
            os.environ["DESKWIDGETS_DRY_RUN"] = "1"
        self.assertIn("tidak ditemukan", r["state"]["problem"])
        self.assertEqual(r["state"]["prs"], [])

    def test_disabled(self):
        conflicts.check_once(runner=FakeGh({APP + "12": pr(False, "dirty")}))
        c = core.load_config()
        c["conflicts"] = {"enabled": False}
        core.save_config(c)
        r = conflicts.check_once(runner=FakeGh({}))
        self.assertEqual(r["state"]["prs"], [])
        self.assertIn("dimatikan", r["state"]["problem"])

    def test_settings(self):
        self.assertEqual(conflicts.settings({})["interval"], 300)
        self.assertEqual(conflicts.settings({"conflicts": {"interval": 5}})["interval"], conflicts.MIN_INTERVAL)
        self.assertFalse(conflicts.settings({"conflicts": {"enabled": False}})["enabled"])

    def test_is_due(self):
        self.assertTrue(conflicts.is_due({}, 300))
        self.assertFalse(conflicts.is_due({"checkedAt": core.now_iso()}, 300))
        self.assertTrue(conflicts.is_due({"checkedAt": "2020-01-01T00:00:00Z"}, 300))

    def test_dry_run_does_not_call_gh(self):
        r = conflicts.check_once()
        self.assertIn("dry run", r["state"]["problem"])

    def test_autolog_off(self):
        c = core.load_config()
        c["notes"] = {"autoLog": False}
        core.save_config(c)
        conflicts.check_once(runner=FakeGh({APP + "12": pr(False, "dirty")}))
        self.assertNotIn("konflik", self.notes())

    def test_cli(self):
        conflicts.check_once(runner=FakeGh({APP + "12": pr(False, "dirty"), SITE + "7": pr(True, "clean")}))
        out = subprocess.run([sys.executable, DESKCTL, "audit", "conflicts"], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn("my-app#12", out.stdout)
        self.assertIn("KONFLIK", out.stdout)
        self.assertIn("1 PR konflik", out.stdout)
        js = subprocess.run([sys.executable, DESKCTL, "audit", "conflicts", "--json"], capture_output=True, text=True)
        self.assertEqual(json.loads(js.stdout)["prs"][0]["state"], "conflict")
        bad = subprocess.run([sys.executable, DESKCTL, "audit", "conflicts", "--x"], capture_output=True, text=True)
        self.assertEqual(bad.returncode, 2)

    def test_cli_once_without_gh(self):
        c = core.load_config()
        c["conflicts"] = {"ghPath": os.path.join(self.home, "missing-gh")}
        core.save_config(c)
        env = dict(os.environ)
        env.pop("DESKWIDGETS_DRY_RUN")
        out = subprocess.run([sys.executable, DESKCTL, "audit", "conflicts", "--once"], capture_output=True,
                             text=True, env=env)
        self.assertEqual(out.returncode, 1)
        self.assertIn("gh (GitHub CLI) tidak ditemukan", out.stderr)


class HubConflictsTest(ConflictsBase):
    def test_tick_checks_when_watch_changes_and_shares_checked_at(self):
        from deskwidgets import server
        gh = FakeGh({APP + "12": pr(False, "dirty")})
        hub = server.Hub(0.1, conflict_runner=gh)
        hub._conflicts_tick()
        n = len(gh.calls)
        self.assertGreater(n, 0)
        self.assertEqual(conflicts.read_state()["prs"][0]["state"], "conflict")
        hub._conflicts_tick()                   # not due, same PRs: nothing asked
        self.assertEqual(len(gh.calls), n)
        d = self.read_json("audit.json")
        d["items"].append({"id": "7", "task": "New", "status": "review", "pr": "app#20"})
        self.write_json("audit.json", d)
        hub._conflicts_tick()                   # a new PR to watch: checked at once
        self.assertGreater(len(gh.calls), n)
        hub2 = server.Hub(0.1, conflict_runner=gh)
        m = len(gh.calls)
        hub2._conflicts_tick()                  # fresh state from another process: skipped
        self.assertEqual(len(gh.calls), m)


class ConflictsServerTest(ServerTest):
    def test_audit_view_and_api(self):
        self.init_audit()
        self.write_json("pr-conflicts.json", {"version": 1, "problem": None, "checkedAt": core.now_iso(), "prs": [
            {"item": "2", "pr": "my-app#12", "state": "conflict", "since": core.now_iso()}]})
        status, body, _ = self.request("GET", "/api/audit")
        self.assertEqual(status, 200)
        it = next(i for i in body["items"] if i["id"] == "2")
        self.assertTrue(it["conflict"])
        self.assertEqual(it["conflictPrs"], ["my-app#12"])
        self.assertTrue(it["prs"][0]["conflict"])
        other = next(i for i in body["items"] if i["id"] == "1")
        self.assertFalse(other["conflict"])
        status, body, _ = self.request("GET", "/api/conflicts")
        self.assertEqual(status, 200)
        self.assertEqual(body["prs"][0]["state"], "conflict")
        status, body, _ = self.request("GET", "/api/state")
        self.assertIn("conflicts", body)


if __name__ == "__main__":
    unittest.main()
