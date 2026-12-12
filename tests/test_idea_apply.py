"""Rencana Ide "Terapkan": which repo an idea belongs to, and `deskctl ide apply` sending it to that repo's PM.

Never touches a real pane: herdr is faked (core.herdr_json) and DESKWIDGETS_DRY_RUN=1 only logs the commands."""

import os

from helpers import DataDirTest
from test_routing import FakeHerdr

from deskwidgets import cli, core


REPOS = [{"owner": "o", "name": "tickethub-app", "label": "app"},
         {"owner": "o", "name": "tickethub-stack", "label": "stack", "keywords": ["api", "endpoint"]},
         {"owner": "o", "name": "tickethub-bot", "label": "bot", "keywords": "telegram, wa"}]


class IdeaRepoMatchTest(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        self.write_json("config.json", {"version": 2, "default": "app", "repos": REPOS,
                                        "terminal": {"backend": "herdr", "target": ""}})
        self.c = core.load_config()

    def label(self, **it):
        r = core.idea_repo_match(it, self.c)
        return (r["repo"]["label"] if r["repo"] else None, r["via"], [x["label"] for x in r["choices"]])

    def test_field_wins(self):
        self.assertEqual(self.label(title="perbaiki api di app", repo="bot"), ("bot", "field", ["bot"]))
        # unknown repo in the field (removed from config) = not set
        self.assertEqual(self.label(title="x di stack", repo="hilang")[:2], ("stack", "teks"))

    def test_named_in_text(self):
        for t in ("Cache hotel di stack", "tickethub-app: foto hotel", "lanjutkan app#12", "o/tickethub-bot ganti nama",
                  "STACK: rate limit"):
            self.assertEqual(self.label(title=t)[1], "teks", t)
        self.assertEqual(self.label(title="Ide baru", note="kerjakan di stack")[0], "stack")
        self.assertEqual(self.label(title="tickethub-app: foto hotel")[0], "app")
        # part of another word is no mention: "apps", "stacking", "my-app"
        self.assertEqual(self.label(title="apps stacking my-app")[0], None)

    def test_keywords_after_text(self):
        self.assertEqual(self.label(title="endpoint baru untuk harga"), ("stack", "kata kunci", ["stack"]))
        self.assertEqual(self.label(title="notifikasi telegram"), ("bot", "kata kunci", ["bot"]))
        # a repo named in the text beats keywords of another repo
        self.assertEqual(self.label(title="endpoint harga di app")[:2], ("app", "teks"))

    def test_ambiguous_or_unknown_never_guesses(self):
        self.assertEqual(self.label(title="samakan app dan stack"), (None, "", ["app", "stack"]))
        self.assertEqual(self.label(title="api untuk telegram"), (None, "", ["stack", "bot"]))
        self.assertEqual(self.label(title="Ide tanpa petunjuk"), (None, "", ["app", "stack", "bot"]))

    def test_apply_text(self):
        t = core.idea_apply_text({"id": "7", "title": "Cache hotel", "note": "pakai redis", "target": "2027-01",
                                  "priority": "Tinggi"})
        self.assertEqual(t.split("\n"), ["[Widget Ide #7] Terapkan ide: Cache hotel", "pakai redis",
                                         "Target: Jan 2027 · Prioritas: Tinggi",
                                         "Buat tugasnya (deskctl audit add) lalu kerjakan sesuai alur biasa."])
        self.assertEqual(len(core.idea_apply_text({"id": "1", "title": "x"}).split("\n")), 3)

    def test_set_repo(self):
        core.idea_add("Ide A")
        self.assertEqual(core.idea_set("1", "repo", "tickethub-stack").data["idea"]["repo"], "stack")
        with self.assertRaises(core.DeskError):
            core.idea_set("1", "repo", "nggak-ada")
        self.assertNotIn("repo", core.idea_set("1", "repo", "-").data["idea"])


class IdeaApplyTest(DataDirTest):
    def setUp(self):
        DataDirTest.setUp(self)
        self.herdr = FakeHerdr({"wY:p1": ("wY:t1", "pm"), "wY:p2": ("wY:t2", "prog-1"), "wZ:p1": ("wZ:t1", "pm")},
                               workspaces={"w1": "pm", "wY": "stack", "wZ": "app"},
                               labels={"wY:p1": "stack/pm", "wY:p2": "stack/prog-1", "wZ:p1": "app/pm"})
        self._orig = core.herdr_json
        core.herdr_json = self.herdr
        self.write_json("config.json", {"version": 2, "default": "app", "repos": REPOS,
                                        "terminal": {"backend": "herdr", "target": "w1:p34", "follow": "fixed"}})
        core.idea_add("Rate limit di stack", "bulan depan", "Tinggi", "per user")
        core.idea_add("Samakan app dan stack")
        core.idea_add("Bot: balasan otomatis", note="untuk bot")

    def tearDown(self):
        core.herdr_json = self._orig
        DataDirTest.tearDown(self)

    def log(self):
        p = os.path.join(self.home, "prompt-dryrun.log")
        if not os.path.exists(p):
            return ""
        with open(p, encoding="utf-8") as f:
            return f.read()

    def cli(self, *args):
        o = cli.IO()
        try:
            cli.run(list(args), o)
            code = 0
        except cli.Exit as e:
            code = e.code
        except core.DeskError as e:
            o.eprint(e.message)
            code = e.code
        return code, o.out.getvalue(), o.err.getvalue()

    def idea(self, iid):
        return next(i for i in core.ideas_read() if i["id"] == iid)

    def test_apply_sends_to_repo_pm_and_marks_dikerjakan(self):
        code, out, err = self.cli("ide", "apply", "1")
        self.assertEqual(code, 0, err)
        self.assertIn("dikirim ke PM stack (stack/pm)", out)
        log = self.log()
        self.assertIn("agent prompt wY:p1", log)
        self.assertIn("[Widget Ide #1] Terapkan ide: Rate limit di stack", log)
        self.assertNotIn("wY:p2", log)          # programmer tab is never the PM
        self.assertNotIn("w1:p34", log)         # nor the dead terminal.target
        it = self.idea("1")
        self.assertEqual((it["status"], it["repo"], it["appliedTo"]), ("dikerjakan", "stack", "stack/pm"))
        self.assertTrue(it["appliedAt"])
        self.assertIn("-> dikirim ke PM stack", core.idea_line(it))

    def test_ambiguous_lists_choices_and_changes_nothing(self):
        code, out, err = self.cli("ide", "apply", "2")
        self.assertEqual(code, 2)
        self.assertIn("--repo", err)
        self.assertIn("app, stack", err)
        self.assertEqual(self.log(), "")
        self.assertEqual(self.idea("2")["status"], "ide")
        code, out, err = self.cli("ide", "apply", "--repo", "app", "2")
        self.assertEqual(code, 0, err)
        self.assertIn("agent prompt wZ:p1", self.log())
        self.assertEqual(self.idea("2")["repo"], "app")

    def test_no_live_pm_is_an_error_and_status_unchanged(self):
        code, out, err = self.cli("ide", "apply", "3")       # bot: no herdr workspace "bot"
        self.assertEqual(code, 1)
        self.assertIn("tidak ada sesi PM yang hidup untuk repo bot", err)
        self.herdr.shells.add("wY:p1")                       # stack/pm is a plain shell now
        code, out, err = self.cli("ide", "apply", "1")
        self.assertIn("tidak ada sesi PM yang hidup untuk repo stack", err)
        self.assertEqual(self.log(), "")
        self.assertEqual((self.idea("1")["status"], self.idea("3")["status"]), ("ide", "ide"))
        self.assertNotIn("appliedAt", self.idea("1"))

    def test_repo_field_set_from_cli_wins(self):
        self.assertEqual(self.cli("ide", "set", "2", "repo", "stack")[0], 0)
        code, out, err = self.cli("ide", "apply", "2")
        self.assertEqual(code, 0, err)
        self.assertIn("agent prompt wY:p1", self.log())

    def test_unknown_repo_option(self):
        code, out, err = self.cli("ide", "apply", "1", "--repo", "web")
        self.assertEqual(code, 1)
        self.assertIn("pilihan: app, stack, bot", err)
        self.assertEqual(self.log(), "")

    def test_without_herdr_uses_tmux_repos_pm(self):
        core.herdr_json = lambda args, c=None: (None, None)
        self.write_json("config.json", {"version": 2, "default": "app", "terminal": {"backend": "tmux", "target": ""},
                                        "repos": [dict(REPOS[1], pm="pm:0.1"), REPOS[0]]})
        r = core.idea_apply("1", claude=lambda b, p: True if p == "pm:0.1" else None, lay=False)
        self.assertEqual((r.data["pm"]["backend"], r.data["pm"]["pane"]), ("tmux", "pm:0.1"))
        self.assertIn("pm:0.1", self.log())
        self.assertEqual(self.idea("1")["appliedTo"], "pm:0.1")
