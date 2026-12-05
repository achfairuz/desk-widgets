"""Dynamic Island (native macOS app): `island` is on by default and switched off through widgets.disabled."""

import os
import subprocess
import sys

from helpers import DESKCTL, DataDirTest, ServerTest
from deskwidgets import core


class IslandConfigTest(DataDirTest):
    def run_cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ))
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def test_default_on_for_old_and_new_configs(self):
        self.assertTrue(core.default_on_enabled({}, "island"))
        self.assertTrue(core.default_on_enabled({"org": "o", "repos": []}, "island"))            # legacy config
        self.assertTrue(core.default_on_enabled({"version": 2, "widgets": {"enabled": ["audit"]}}, "island"))
        self.assertFalse(core.default_on_enabled({"version": 2, "widgets": {"disabled": ["Dynamic-Island"]}}, "island"))
        self.assertEqual(core.norm_widget("dynamic-island"), "island")

    def test_enable_disable_widget(self):
        self.init_audit()
        rc, out, err = self.run_cli("config", "show")
        self.assertEqual(rc, 0, err)
        self.assertIn("island  : nyala", out)
        rc, out, err = self.run_cli("config", "disable-widget", "island", "notes")
        self.assertEqual(rc, 0, err)
        self.assertIn("island  : mati", out)
        w = self.read_json("config.json")["widgets"]
        self.assertEqual(w["disabled"], ["island"])
        self.assertNotIn("notes", w["enabled"])
        self.assertNotIn("island", w["enabled"])
        # every profile shares the switch; other profiles' lists are not created by it
        self.run_cli("config", "set", "profile.name", "design")
        rc, out, err = self.run_cli("config", "enable-widget", "island")
        self.assertEqual(rc, 0, err)
        self.assertIn("island  : nyala", out)
        w = self.read_json("config.json")["widgets"]
        self.assertNotIn("disabled", w)
        self.assertNotIn("byProfile", w)
        rc, out, err = self.run_cli("config", "enable-widget", "nope")
        self.assertEqual(rc, 1)
        self.assertIn("island", err)


class IslandServerTest(ServerTest):
    def test_web_ui_ignores_island(self):
        self.init_audit()
        c = self.read_json("config.json")
        c["widgets"] = {"enabled": ["audit", "notes"], "disabled": ["island"]}
        self.write_json("config.json", c)
        st, s, _ = self.request("GET", "/api/state")
        self.assertEqual(st, 200)
        self.assertEqual(s["config"]["widgets"], ["audit", "notes"])
        self.assertNotIn("island", [w["id"] for w in s["widgets"]])
        st, _, _ = self.request("POST", "/api/config", {"key": "widgets.enabled", "value": ["audit", "timer"]})
        self.assertEqual(st, 200)
        self.assertEqual(self.read_json("config.json")["widgets"], {"enabled": ["audit", "timer"], "disabled": ["island"]})
