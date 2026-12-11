"""Rencana Ide widget: ideas.json rules (core) and `deskctl ide …` (cli)."""

import datetime
import json
import os
import subprocess
import sys
import unittest

from helpers import DESKCTL, DataDirTest

from deskwidgets import core


class IdeaRulesTest(unittest.TestCase):
    def test_targets(self):
        for a, t in (("", "nanti"), ("nanti", "nanti"), ("Later", "nanti"), ("bulan ini", "bulan ini"),
                     ("bulan-ini", "bulan ini"), ("BULAN_INI", "bulan ini"), ("bulan depan", "bulan depan"),
                     ("bulan-depan", "bulan depan"), ("depan", "bulan depan"), ("kuartal-ini", "kuartal ini"),
                     ("q", "kuartal ini"), ("2027-01", "2027-01"), ("2027-1", "2027-01"), ("2027 12", "2027-12")):
            self.assertEqual(core.norm_idea_target(a), t, a)
        for bad in ("kemarin", "2027-13", "2027-00", "01-2027", "minggu depan"):
            with self.assertRaises(core.DeskError):
                core.norm_idea_target(bad)

    def test_statuses(self):
        for a, st in (("idea", "ide"), ("Rencana", "direncanakan"), ("planned", "direncanakan"), ("doing", "dikerjakan"),
                      ("done", "selesai"), ("drop", "dibuang"), ("dibuang", "dibuang")):
            self.assertEqual(core.norm_idea_status(a), st)
        with self.assertRaises(core.DeskError):
            core.norm_idea_status("review")
        self.assertEqual([core.next_idea_status(s) for s in core.IDEA_STATUSES],
                         ["direncanakan", "dikerjakan", "selesai", "ide", "ide"])

    def test_groups_nearest_first_nanti_last(self):
        today = datetime.date(2026, 11, 20)       # Nov: kuartal ini = up to Dec, after bulan depan
        items = [{"id": "1", "target": "nanti"}, {"id": "2", "target": "2027-01"}, {"id": "3", "target": "kuartal ini"},
                 {"id": "4", "target": "bulan depan"}, {"id": "5", "target": "bulan ini"}, {"id": "6", "target": "2026-09"},
                 {"id": "7", "target": "2026-12"}]
        order = [t for t, _ in core.ideas_grouped(items, today)]
        self.assertEqual(order, ["2026-09", "bulan ini", "bulan depan", "kuartal ini", "2026-12", "2027-01", "nanti"])
        # in the last month of a quarter "kuartal ini" comes before "bulan depan"
        order = [t for t, _ in core.ideas_grouped(items, datetime.date(2026, 12, 11))]
        self.assertEqual(order[:4], ["2026-09", "bulan ini", "kuartal ini", "2026-12"])
        self.assertEqual(core.idea_target_label("2027-01"), "Jan 2027")
        self.assertEqual(core.idea_target_label("bulan depan"), "Bulan depan")

    def test_group_items_open_first_then_priority(self):
        items = [{"id": "1", "target": "nanti", "status": "selesai", "priority": "Tinggi"},
                 {"id": "2", "target": "nanti", "status": "ide", "priority": "Rendah"},
                 {"id": "10", "target": "nanti", "status": "ide", "priority": "Tinggi"},
                 {"id": "3", "target": "nanti", "status": "dibuang", "priority": "Sedang"},
                 {"id": "4", "target": "nanti", "status": "direncanakan", "priority": "Tinggi"}]
        (_, its), = core.ideas_grouped(items)
        self.assertEqual([i["id"] for i in its], ["4", "10", "2", "1", "3"])

    def test_widget_rules(self):
        for a in ("ide", "idea", "ideas", "Rencana-Ide"):
            self.assertEqual(core.norm_widget(a), "ideas")
        for prof in core.PROFILES:
            self.assertIn("ideas", core.profile_available(prof))
        # old configs (no version, explicit lists) get the widget without a migration; widgets.disabled turns it off
        for c in ({}, core.new_install_config(), {"version": 2, "widgets": {"enabled": ["audit"]}},
                  {"version": 2, "profile": {"name": "marketing"}, "widgets": {"byProfile": {"marketing": ["notes"]}}},
                  {"version": 2, "profile": {"name": "design"}}):
            self.assertIn("ideas", core.active_widgets(c))
        c = {"version": 2, "profile": {"name": "marketing"},
             "widgets": {"byProfile": {"marketing": ["notes", "ideas"]}, "disabled": ["ide"]}}
        self.assertEqual(core.profile_widgets(c), ["notes"])             # hand-written list never decides
        self.assertEqual(core.active_widgets(c), ["notes", "channels"])


class IdeaCLITest(DataDirTest):
    def run_cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), capture_output=True, env=os.environ.copy())
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def ideas(self):
        return self.read_json("ideas.json")["ideas"]

    def ok(self, *args):
        rc, out, err = self.run_cli(*args)
        self.assertEqual(rc, 0, err)
        return out

    def test_add_list_set_status_rm(self):
        out = self.ok("ide", "list")
        self.assertIn("belum ada ide", out)
        self.assertIn("ide #1 ditambahkan: Ekspor PDF (bulan depan, Tinggi)", self.ok("ide", "add", "Ekspor PDF", "bulan-depan", "tinggi", "minta klien"))
        self.ok("idea", "add", "Dark mode", "bulan", "ini")        # two-word target without quotes
        self.ok("ide", "add", "Podcast")
        its = self.ideas()
        self.assertEqual([(i["id"], i["target"], i["priority"], i["status"]) for i in its],
                         [("1", "bulan depan", "Tinggi", "ide"), ("2", "bulan ini", "Sedang", "ide"), ("3", "nanti", "Sedang", "ide")])
        self.assertEqual(its[0]["note"], "minta klien")
        self.assertNotIn("note", its[1])
        self.assertTrue(core.parse_iso(its[0]["createdAt"]))
        out = self.ok("ide")
        self.assertLess(out.index("== Bulan ini =="), out.index("== Bulan depan =="))
        self.assertLess(out.index("== Bulan depan =="), out.index("== Nanti =="))
        self.assertEqual(len(json.loads(self.ok("ide", "list", "--json"))), 3)

        self.ok("ide", "status", "2", "rencana")
        self.ok("ide", "set", "podcast", "target", "2027-03")       # by title, case-insensitive
        self.ok("ide", "set", "1", "catatan", "")
        self.ok("ide", "set", "1", "judul", "Ekspor PDF & CSV")
        self.ok("ide", "set", "3", "prio", "rendah")
        its = {i["id"]: i for i in self.ideas()}
        self.assertEqual(its["2"]["status"], "direncanakan")
        self.assertEqual(its["3"]["target"], "2027-03")
        self.assertEqual(its["3"]["priority"], "Rendah")
        self.assertNotIn("note", its["1"])
        self.assertEqual(its["1"]["title"], "Ekspor PDF & CSV")
        self.assertIn("updatedAt", its["1"])
        self.assertIn("== Mar 2027 ==", self.ok("ide"))

        self.assertIn("ide #3 dihapus", self.ok("ide", "rm", "3"))
        self.assertIn("ide #3 ditambahkan: Baru", self.ok("ide", "add", "Baru"))   # max id + 1, like links/kpi

    def test_errors(self):
        self.ok("ide", "add", "A")
        for args, msg in ((("ide", "add", "B", "kemarin"), "target harus"),
                          (("ide", "add", "B", "nanti", "penting"), "prioritas harus"),
                          (("ide", "status", "1", "review"), "status ide harus"),
                          (("ide", "set", "1", "warna", "x"), "field ide harus"),
                          (("ide", "set", "1", "judul", ""), "tidak boleh kosong"),
                          (("ide", "rm", "9"), "ide '9' tidak ada")):
            rc, out, err = self.run_cli(*args)
            self.assertEqual(rc, 1, args)
            self.assertIn(msg, err)
        rc, out, err = self.run_cli("ide", "bogus")
        self.assertEqual(rc, 2)
        self.assertIn("pakai: deskctl ide", err)
        self.assertEqual(len(self.ideas()), 1)
        self.assertIn("deskctl ide [list]", self.ok("ide", "--help"))
        self.assertIn("deskctl ide add", self.ok("help"))

    def test_task_active_profile(self):
        self.ok("ide", "add", "Konten Natal", "bulan-ini", "Tinggi", "3 video")
        self.ok("config", "set", "profile.name", "marketing")
        out = self.ok("ide", "task", "1", "45")
        self.assertIn("ide #1: dikerjakan -> tugas #1 (tasks-marketing.json)", out)
        t = self.read_json("tasks-marketing.json")["items"][0]
        self.assertEqual((t["area"], t["task"], t["priority"], t["estimateMin"], t["note"], t["status"]),
                         ("Ide", "Konten Natal", "Tinggi", 45, "3 video", "belum"))
        i = self.ideas()[0]
        self.assertEqual((i["status"], i["taskId"], i["taskProfile"]), ("dikerjakan", "1", "marketing"))
        self.assertIn("-> tugas #1 (marketing)", self.ok("ide"))
        rc, out, err = self.run_cli("ide", "task", "1")
        self.assertEqual(rc, 1)
        self.assertIn("sudah jadi tugas #1", err)

    def test_task_developer_and_profile_flag(self):
        self.ok("ide", "add", "A")
        self.ok("ide", "add", "B")
        self.assertFalse(os.path.exists(os.path.join(self.home, "audit.json")))
        out = self.ok("ide", "task", "1")       # developer without audit.json: created, like deskctl audit add
        self.assertIn("(audit.json)", out)
        d = self.read_json("audit.json")
        self.assertEqual((d["title"], [i["task"] for i in d["items"]]), ("Audit UI", ["A"]))
        self.assertEqual((self.ideas()[0]["status"], self.ideas()[0]["taskProfile"]), ("dikerjakan", "developer"))
        self.ok("ide", "add", "C")
        self.ok("ide", "task", "C")             # an existing audit.json gets the next id
        self.assertEqual([(i["id"], i["task"]) for i in self.read_json("audit.json")["items"]], [("1", "A"), ("2", "C")])
        self.ok("ide", "task", "B", "--profile", "design")
        self.assertEqual(self.read_json("tasks-design.json")["items"][0]["task"], "B")
        self.assertEqual(self.ideas()[1]["taskProfile"], "design")

    def test_widget_toggle_cli(self):
        self.init_audit()
        self.assertIn("ideas", self.ok("config", "show").split("widgets : ")[1].split("\n")[0].split())
        self.ok("config", "disable-widget", "ide")
        w = self.read_json("config.json")["widgets"]
        self.assertEqual(w["disabled"], ["ideas"])
        self.assertNotIn("ideas", w.get("enabled", []))
        self.assertNotIn("ideas", self.ok("config", "show").split("widgets : ")[1].split("\n")[0].split())
        self.ok("config", "set", "profile.name", "design")
        self.assertNotIn("ideas", self.ok("config", "show").split("widgets : ")[1].split("\n")[0].split())
        self.ok("config", "enable-widget", "idea")
        self.assertNotIn("disabled", self.read_json("config.json")["widgets"])
        self.assertNotIn("byProfile", self.read_json("config.json")["widgets"])

    def test_mobile_home(self):
        from deskwidgets import mobile
        core.idea_add("Buka", "bulan-depan")
        core.idea_add("Selesai", "bulan-ini")
        core.idea_status("2", "selesai")
        core.idea_add("Dekat", "bulan-ini", "Tinggi")
        c = core.load_config()
        h = mobile.home(c)
        self.assertEqual([(i["id"], i["targetLabel"], i["status"]) for i in h["ideas"]],
                         [("3", "Bulan ini", "ide"), ("1", "Bulan depan", "ide")])
        core.set_default_on(c, "ideas", False)
        self.assertEqual(mobile.home(c)["ideas"], [])

    def test_hand_written_file(self):
        with open(os.path.join(self.home, "ideas.json"), "w") as f:
            json.dump({"ideas": [{"title": "Tanpa id"}, {"id": "7", "title": "X", "target": "aneh", "status": "??"}, "bukan"]}, f)
        its = core.ideas_read()
        self.assertEqual([(i["id"], i["target"], i["status"]) for i in its], [("1", "nanti", "ide"), ("7", "nanti", "ide")])
        with open(os.path.join(self.home, "ideas.json"), "w") as f:
            f.write("{rusak")
        rc, out, err = self.run_cli("ide", "add", "Z")
        self.assertEqual(rc, 1)
        self.assertIn("ideas.json tidak valid", err)
        with open(os.path.join(self.home, "ideas.json")) as f:
            self.assertEqual(f.read(), "{rusak")


if __name__ == "__main__":
    unittest.main()
