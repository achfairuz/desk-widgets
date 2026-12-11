import datetime
import json
import os
import subprocess
import sys
import unittest

from helpers import DESKCTL, DataDirTest

from deskwidgets import core


class ToolsRulesTest(unittest.TestCase):
    def test_norm_aliases(self):
        for a in ("devtools", "dev-tools", "alat-dev", "Alat-Dev"):
            self.assertEqual(core.norm_widget(a), "devtools")
        for a in ("designtools", "design-tools", "alat-desain", "alatdesain"):
            self.assertEqual(core.norm_widget(a), "designtools")
        for a in ("channels", "kanal", "kanal-marketing", "marketing-channels"):
            self.assertEqual(core.norm_widget(a), "channels")

    def test_profile_available(self):
        self.assertEqual(core.profile_available("developer"), core.WIDGETS + ["ideas", "devtools"])
        self.assertEqual(core.profile_available("marketing"),
                         ["audit", "calendar", "schedule", "timer", "notes", "links", "kpi", "palette", "ideas", "channels"])
        self.assertEqual(core.profile_available("design"),
                         ["audit", "calendar", "schedule", "timer", "notes", "palette", "moodboard", "links", "ideas", "designtools"])
        self.assertEqual(core.PROFILE_TOOLS, {"developer": "devtools", "marketing": "channels", "design": "designtools"})

    def test_active_widgets_default_on_and_hand_written_lists_ignored(self):
        # old config (no version) and new config: the tool of the profile is on
        self.assertEqual(core.active_widgets({})[-1], "devtools")
        self.assertEqual(core.active_widgets(core.new_install_config())[-1], "devtools")
        c = {"version": 2, "profile": {"name": "design"}}
        self.assertEqual(core.active_widgets(c), ["audit", "timer", "notes", "palette", "moodboard", "ideas", "designtools"])
        # written by hand into the lists: does not decide anything
        c = {"version": 2, "profile": {"name": "marketing"},
             "widgets": {"enabled": ["audit", "devtools"], "byProfile": {"marketing": ["notes", "channels", "devtools"]},
                         "disabled": ["channels"]}}
        self.assertEqual(core.profile_widgets(c), ["notes"])
        self.assertEqual(core.active_widgets(c), ["notes", "ideas"])
        c["profile"]["name"] = "developer"
        self.assertEqual(core.profile_widgets(c), ["audit"])
        self.assertEqual(core.active_widgets(c), ["audit", "ideas", "devtools"])

    def test_plan_dates_and_statuses(self):
        t = datetime.date(2026, 12, 5)
        self.assertEqual(core.parse_plan_date("2026-12-08", t), "2026-12-08")
        self.assertEqual(core.parse_plan_date("hari-ini", t), "2026-12-05")
        self.assertEqual(core.parse_plan_date("Today", t), "2026-12-05")
        self.assertEqual(core.parse_plan_date("besok", t), "2026-12-06")
        self.assertEqual(core.parse_plan_date("tomorrow", t), "2026-12-06")
        self.assertEqual(core.parse_plan_date("+30", t), "2027-01-04")
        for bad in ("2026-02-30", "08-12-2026", "kemarin", "+", "-1", ""):
            with self.assertRaises(core.DeskError):
                core.parse_plan_date(bad, t)
        for a, st in (("idea", "ide"), ("IDE", "ide"), ("draft", "draft"), ("scheduled", "terjadwal"),
                      ("jadwal", "terjadwal"), ("published", "tayang"), ("live", "tayang"), ("posted", "tayang")):
            self.assertEqual(core.norm_content_status(a), st)
        with self.assertRaises(core.DeskError):
            core.norm_content_status("arsip")

    def test_figma_urls(self):
        self.assertEqual(core.norm_figma_url("figma.com/file/x"), "https://figma.com/file/x")
        self.assertEqual(core.norm_figma_url("https://www.figma.com/design/abc/Landing"),
                         "https://www.figma.com/design/abc/Landing")
        for bad in ("https://example.com/figma.com", "https://notfigma.com/x", "https://figma.com.evil.io/x",
                    "ftp://figma.com/x", "javascript:alert(1)"):
            with self.assertRaises(core.DeskError):
                core.norm_figma_url(bad)
        self.assertEqual(core.figma_title("https://www.figma.com/design/abc/Landing-Page%20v2?node-id=1"),
                         "Landing Page v2")
        self.assertEqual(core.figma_title("https://figma.com"), "https://figma.com")


class ToolsCLITest(DataDirTest):
    def run_cli(self, *args):
        # deskctl always writes UTF-8 bytes; decode them as UTF-8, not with the locale encoding (cp1252 on Windows).
        p = subprocess.run([sys.executable, DESKCTL] + list(args), capture_output=True, env=os.environ.copy())
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def widgets(self):
        return self.read_json("config.json").get("widgets", {})

    def test_profile_tool_widgets_cli(self):
        self.init_audit()
        rc, out, err = self.run_cli("config", "show")
        self.assertEqual(rc, 0, err)
        self.assertIn("widgets : audit calendar schedule timer notes prompt pmDialog ideas devtools\n", out)
        # off / on through widgets.disabled only
        rc, out, err = self.run_cli("config", "disable-widget", "alat-dev")
        self.assertEqual(rc, 0, err)
        self.assertIn("widgets : audit calendar schedule timer notes prompt pmDialog ideas\n", out)
        self.assertEqual(self.widgets(), {"disabled": ["devtools"]})
        rc, out, err = self.run_cli("config", "disable-widget", "notes")
        self.assertEqual(self.widgets()["enabled"], ["audit", "calendar", "schedule", "timer", "prompt", "pmDialog", "herdr"])
        rc, out, err = self.run_cli("config", "enable-widget", "devtools", "notes")
        self.assertEqual(rc, 0, err)
        w = self.widgets()
        self.assertNotIn("disabled", w)
        self.assertEqual(w["enabled"], ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr"])
        # another profile's tool is unknown here
        rc, out, err = self.run_cli("config", "enable-widget", "kanal")
        self.assertEqual(rc, 1)
        self.assertIn("widget tidak dikenal: kanal", err)

        rc, out, err = self.run_cli("config", "set", "profile.name", "marketing")
        self.assertIn("widgets : audit calendar schedule timer notes links kpi ideas channels\n", out)
        rc, out, err = self.run_cli("config", "disable-widget", "devtools")
        self.assertEqual(rc, 1)
        self.assertIn("widget tidak dikenal di profil marketing: devtools", err)
        rc, out, err = self.run_cli("config", "disable-widget", "kanal-marketing", "kpi")
        self.assertEqual(rc, 0, err)
        self.assertIn("widgets : audit calendar schedule timer notes links ideas\n", out)
        w = self.widgets()
        self.assertEqual(w["disabled"], ["channels"])
        self.assertEqual(w["byProfile"], {"marketing": ["audit", "calendar", "schedule", "timer", "notes", "links"]})

        rc, out, err = self.run_cli("config", "set", "profile.name", "design")
        self.assertIn("widgets : audit timer notes palette moodboard ideas designtools\n", out)
        rc, out, err = self.run_cli("config", "enable-widget", "channels")
        self.assertEqual(rc, 1)
        self.assertIn("widget tidak dikenal di profil design: channels", err)
        rc, out, err = self.run_cli("config", "enable-widget", "kpi")
        self.assertEqual(rc, 1)                       # design no longer has kpi
        rc, out, err = self.run_cli("config", "disable-widget", "alatdesain")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.widgets()["disabled"], ["channels", "designtools"])
        rc, out, err = self.run_cli("config", "enable-widget", "links")
        self.assertIn("widgets : audit timer notes palette moodboard links ideas\n", out)
        rc, out, err = self.run_cli("config", "set", "profile.name", "marketing")
        rc, out, err = self.run_cli("config", "enable-widget", "moodboard")
        self.assertEqual(rc, 1)                       # marketing no longer has moodboard
        # no tool widget ever lands in a list
        w = self.widgets()
        tools = set(core.PROFILE_TOOLS.values())
        self.assertFalse(tools & set(w.get("enabled", [])))
        for v in w["byProfile"].values():
            self.assertFalse(tools & set(v))

    def test_figma_cli(self):
        rc, out, err = self.run_cli("tools", "figma")
        self.assertEqual(rc, 0, err)
        self.assertIn("belum ada tautan Figma", out)
        rc, out, err = self.run_cli("tools", "figma", "add", "https://www.figma.com/design/abc/Landing")
        self.assertEqual(rc, 0, err)
        self.assertIn("figma #1 ditambahkan: Landing -> https://www.figma.com/design/abc/Landing", out)
        rc, out, err = self.run_cli("tools", "figma", "add", "figma.com/file/xyz/Brand-Kit%202", "Brand ✓", "--json")
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["figma"], {"id": "2", "title": "Brand ✓", "url": "https://figma.com/file/xyz/Brand-Kit%202"})
        rc, out, err = self.run_cli("tools", "figma", "add", "https://dribbble.com/shots/1")
        self.assertEqual(rc, 1)
        self.assertIn("bukan tautan Figma", err)
        rc, out, err = self.run_cli("tools", "figma", "list")
        self.assertIn("1    Landing", out)
        self.assertIn("2    Brand ✓", out)
        rc, out, err = self.run_cli("tools", "figma", "remove", "landing")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("tools", "figma", "add", "figma.com/design/q/Icons-Set")
        self.assertIn("figma #3 ditambahkan: Icons Set", out)   # ids are not reused
        rc, out, err = self.run_cli("tools", "figma", "--json")
        self.assertEqual([i["id"] for i in json.loads(out)["figma"]], ["2", "3"])
        rc, out, err = self.run_cli("tools", "figma", "remove", "nope")
        self.assertEqual(rc, 1)
        rc, out, err = self.run_cli("tools", "figma", "add")
        self.assertEqual(rc, 2)
        self.assertEqual(self.read_json("design-tools.json"), {"figma": [
            {"id": "2", "title": "Brand ✓", "url": "https://figma.com/file/xyz/Brand-Kit%202"},
            {"id": "3", "title": "Icons Set", "url": "https://figma.com/design/q/Icons-Set"}]})

    def test_content_cli(self):
        today = datetime.date.today()
        rc, out, err = self.run_cli("content")
        self.assertEqual(rc, 0, err)
        self.assertIn("belum ada rencana konten", out)
        rc, out, err = self.run_cli("content", "add", "2099-01-02", "Blog tahun baru", "Blog", "draft")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("content", "add", "besok", "Reels promo", "Instagram")
        self.assertEqual(rc, 0, err)
        self.assertIn("konten #2 ditambahkan", out)
        rc, out, err = self.run_cli("tools", "content", "add", "+0", "Story", "", "scheduled", "--json")
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["item"], {"id": "3", "date": today.isoformat(), "title": "Story",
                                                   "channel": "", "status": "terjadwal"})
        rc, out, err = self.run_cli("content", "list")
        lines = out.splitlines()
        self.assertEqual([l.split()[0] for l in lines], ["3", "2", "1"])     # sorted by date
        self.assertEqual(lines[1].split(), ["2", (today + datetime.timedelta(days=1)).isoformat(), "ide",
                                            "Instagram", "Reels", "promo"])
        self.assertEqual(lines[0].split()[3], "-")                         # no channel
        rc, out, err = self.run_cli("content", "status", "reels promo", "published")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("content", "move", "1", "hari-ini")
        self.assertEqual(rc, 0, err)
        items = {i["id"]: i for i in self.read_json("content-plan.json")["items"]}
        self.assertEqual(items["2"]["status"], "tayang")
        self.assertEqual(items["1"]["date"], today.isoformat())
        rc, out, err = self.run_cli("content", "move", "1", "2026-13-01")
        self.assertEqual(rc, 1)
        self.assertIn("tanggal tidak valid", err)
        rc, out, err = self.run_cli("content", "add", "besok", "X", "Blog", "arsip")
        self.assertEqual(rc, 1)
        self.assertIn("status tidak dikenal: arsip", err)
        rc, out, err = self.run_cli("content", "status", "99", "ide")
        self.assertEqual(rc, 1)
        rc, out, err = self.run_cli("content", "add", "besok")
        self.assertEqual(rc, 2)
        rc, out, err = self.run_cli("content", "remove", "story")
        self.assertEqual(rc, 0, err)
        self.assertEqual(sorted(i["id"] for i in self.read_json("content-plan.json")["items"]), ["1", "2"])

    def test_tools_summary_cli(self):
        self.write_json("config.json", {"version": 2, "profile": {"name": "design"}, "widgets": {"disabled": ["designtools"]}})
        self.run_cli("tools", "figma", "add", "figma.com/design/a/Home")
        self.run_cli("content", "add", "hari-ini", "Post A", "TikTok")
        self.run_cli("content", "add", "+6", "Post B")
        self.run_cli("content", "add", "+7", "Post C")
        rc, out, err = self.run_cli("tools")
        self.assertEqual(rc, 0, err)
        self.assertIn("profil  : design", out)
        self.assertIn("widget  : designtools (Alat Desain) mati", out)
        self.assertIn("figma   : 1 tautan", out)
        self.assertIn("Home", out)
        self.assertIn("konten  : 2 rencana dalam 7 hari ke depan", out)
        self.assertNotIn("Post C", out)
        rc, out, err = self.run_cli("tools", "list", "--json")
        d = json.loads(out)
        self.assertEqual((d["profile"], d["tool"], d["toolOn"], d["contentNext7Days"]), ("design", "designtools", False, 2))
        rc, out, err = self.run_cli("tools", "bogus")
        self.assertEqual(rc, 2)

    def test_broken_files_are_not_overwritten(self):
        for name, cmd in (("design-tools.json", ("tools", "figma", "add", "figma.com/design/a/B")),
                          ("content-plan.json", ("content", "add", "besok", "Post"))):
            p = os.path.join(self.home, name)
            with open(p, "w", encoding="utf-8") as f:
                f.write("{not json")
            rc, out, err = self.run_cli(*cmd)
            self.assertEqual(rc, 1)
            self.assertIn("%s tidak valid" % name, err)
            with open(p, encoding="utf-8") as f:
                self.assertEqual(f.read(), "{not json")
        # hand-written entries without ids are numbered; junk entries skipped
        self.write_json("content-plan.json", {"items": [{"date": "2099-01-01", "title": "A"}, "junk"]})
        rc, out, err = self.run_cli("content", "status", "1", "draft")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.read_json("content-plan.json")["items"][0]["status"], "draft")


if __name__ == "__main__":
    unittest.main()
