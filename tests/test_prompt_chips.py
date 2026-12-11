"""Prompt widget: task chips grouped by day (web/chip-groups.js; same rules as PromptChipGroups in
Sources/PromptWidget.swift, checked there by `DeskWidgets --selftest promptchips`)."""
import json
import os
import shutil
import subprocess
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NODE = shutil.which("node")

SCRIPT = r"""
const { groupByDate, groupLabel } = await import(process.argv[1]);
const items = JSON.parse(process.argv[2]);
const now = new Date(process.argv[3]);
const words = { today: "Hari ini", yesterday: "Kemarin", none: "Lainnya" };
const out = groupByDate(items, now).map((g) => ({ key: g.key, label: groupLabel(g, words, "id-ID"), ids: g.items.map((i) => i.id) }));
console.log(JSON.stringify(out));
"""


def run(items, now):
    url = "file://" + os.path.join(ROOT, "web", "chip-groups.js")
    env = dict(os.environ, TZ="Asia/Jakarta")
    r = subprocess.run([NODE, "--input-type=module", "-e", SCRIPT, url, json.dumps(items), now],
                       capture_output=True, text=True, env=env, check=True)
    return json.loads(r.stdout)


def it(i, created=None, started=None):
    d = {"id": i, "task": "t" + i, "status": "berjalan"}
    if created:
        d["createdAt"] = created
    if started:
        d["startedAt"] = started
    return d


@unittest.skipUnless(NODE, "node not installed")
class PromptChipGroupsTest(unittest.TestCase):
    NOW = "2026-12-11T09:00:00+07:00"

    def test_groups_newest_day_first_then_undated(self):
        items = [
            it("1", "2025-12-09T10:00:00+07:00"),
            it("2", "2026-12-09T08:00:00+07:00"),
            it("3", "2026-12-09T15:00:00+07:00"),
            it("4"),
            it("5", "2026-12-10T23:59:00+07:00"),
            it("6", "2026-12-11T00:01:00+07:00"),
            it("7", started="2026-12-11T08:00:00+07:00"),  # no createdAt: startedAt is used
            it("10"),
            it("9", "2026-12-10T16:00:00Z"),  # 10 Dec 23:00 WIB -> yesterday, before #5 (23:59)
        ]
        got = run(items, self.NOW)
        self.assertEqual([(g["label"], g["ids"]) for g in got], [
            ("Hari ini", ["7", "6"]),
            ("Kemarin", ["5", "9"]),
            ("9 Des", ["3", "2"]),
            ("9 Des 2025", ["1"]),
            ("Lainnya", ["10", "4"]),
        ])
        self.assertEqual([g["key"] for g in got], ["2026-12-11", "2026-12-10", "2026-12-09", "2025-12-09", ""])

    def test_same_time_falls_back_to_id_desc_and_bad_dates_are_undated(self):
        same = "2026-12-11T08:00:00+07:00"
        got = run([it("8", same), it("12", same), it("x", "bukan tanggal")], self.NOW)
        self.assertEqual([(g["label"], g["ids"]) for g in got], [("Hari ini", ["12", "8"]), ("Lainnya", ["x"])])

    def test_empty(self):
        self.assertEqual(run([], self.NOW), [])


if __name__ == "__main__":
    unittest.main()
