"""The phone relay (docs/mobile-api.md "Relay"): keys and configuration, the server's limits on relayed requests,
and the Swift relay core end to end — a Python "phone" encrypts, the core forwards to a real server, no Agora."""

import base64
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest

import aesgcm
from helpers import DESKCTL, ROOT, DataDirTest
from test_mobile import MobileServerTest

from deskwidgets import core, mobile

APP_ID = "0123456789abcdef0123456789abcdef"
# The test vector of docs/mobile-api.md, produced by CryptoKit (`--selftest relay`).
VECTOR_C = "PCCiOf/HsH78Y+qJDb0CDYfLLeoHsMpCRqYu"


class VectorTest(unittest.TestCase):
    def test_documented_vector(self):
        key, nonce = bytes(range(32)), bytes(range(12))
        aad = b"dwr1|up|0123456789ab|00112233445566778899aabbccddeeff|0|1"
        sealed = aesgcm.seal(key, nonce, b'{"t":"req"}', aad)
        self.assertEqual(base64.b64encode(sealed).decode(), VECTOR_C)
        self.assertEqual(aesgcm.open_(key, nonce, sealed, aad), b'{"t":"req"}')
        with self.assertRaises(ValueError):
            aesgcm.open_(key, nonce, sealed, aad.replace(b"up", b"down"))


class RelayServerTest(MobileServerTest):
    def configure(self):
        core.save_config(dict(core.load_config(), relay={"appId": APP_ID}))

    def test_pairing_gives_each_phone_its_own_key(self):
        r = self.pair()
        relay = r["relay"]
        self.assertEqual((relay["enabled"], relay["appId"], relay["userId"]), (False, "", "phone-" + r["deviceId"]))
        self.assertRegex(relay["macUserId"], r"^mac-[0-9a-f]{12}$")
        self.assertEqual(len(base64.b64decode(relay["key"])), 32)
        other = self.pair("HP 2")["relay"]
        self.assertNotEqual(other["key"], relay["key"])
        self.assertEqual(other["macUserId"], relay["macUserId"])
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.home, "mobile-devices.json")).st_mode), 0o600)
        self.configure()
        st, now = self.m("GET", "/relay")                       # enabled later: no need to pair again
        self.assertEqual((st, now["enabled"], now["appId"], now["key"]), (200, True, APP_ID, other["key"]))
        self.assertEqual(self.m("GET", "/relay", token="nope")[0], 401)

    def test_old_pairings_get_a_key_and_revoke_removes_it(self):
        r = self.pair()
        d = self.read_json("mobile-devices.json")
        del d["devices"][0]["relayKey"]
        self.write_json("mobile-devices.json", d)
        self.assertEqual(self.m("GET", "/relay")[0], 200)
        key = self.read_json("mobile-devices.json")["devices"][0]["relayKey"]
        mobile.revoke(r["deviceId"])
        with open(os.path.join(self.home, "mobile-devices.json"), encoding="utf-8") as f:
            self.assertNotIn(key, f.read())

    def test_relayed_requests_are_limited_by_the_server_too(self):
        r = self.pair()
        mine = {"X-DeskWidgets-Relay-Device": r["deviceId"]}
        self.assertEqual(self.m("GET", "/home", headers=mine)[0], 200)
        self.assertEqual(self.m("GET", "/home", headers={"X-DeskWidgets-Relay-Device": "ffffffffffff"})[0], 401)
        for method, path in (("GET", "/relay"), ("POST", "/pair"), ("GET", "/events")):
            self.assertEqual(self.m(method, path, {} if method == "POST" else None, headers=mine)[0], 403, path)
        for path in ("/api/state", "/api/relay/actions", "/api/health", "/"):
            self.assertEqual(self.request("GET", path, headers=mine)[0], 403, path)    # even with the web token

    def test_actions_for_the_app(self):
        core.hook(json.dumps({"hook_event_name": "Notification", "notification_type": "permission_prompt",
                              "message": "Claude needs your permission to use Bash", "session_id": "s1"}),
                  env={"DESKWIDGETS_ROLE": "pm", "TMUX_PANE": "%7"}, cwd=self.home)
        st, r, _ = self.request("GET", "/api/relay/actions")
        self.assertEqual((st, [sorted(a) for a in r["items"]]), (200, [["id", "kind", "title"]]))
        self.assertEqual(self.request("GET", "/api/relay/actions", token=False)[0], 401)


class RelayCliTest(DataDirTest):
    def cli(self, *args):
        p = subprocess.run([sys.executable, DESKCTL] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ))
        return p.returncode, p.stdout.decode("utf-8"), p.stderr.decode("utf-8")

    def test_config_and_status(self):
        self.assertIn("relay  : off — relay.appId belum diatur", self.cli("mobile", "status")[1])
        self.assertNotEqual(self.cli("config", "set", "relay.appId", "abc")[0], 0)
        self.cli("config", "set", "agora.appId", "f" * 32)
        code, _, err = self.cli("config", "set", "relay.appId", "f" * 32)
        self.assertNotEqual(code, 0)
        self.assertIn("berbeda dari agora.appId", err)
        digits = "12345678901234567890123456789012"          # stays a string, not a JSON number
        code, out, err = self.cli("config", "set", "relay.appId", digits)
        self.assertEqual(code, 0, err)
        self.assertIn("1234…9012", out)
        self.assertNotIn(digits, out + err)
        self.assertEqual(self.read_json("config.json")["relay"]["appId"], digits)
        out = self.cli("mobile", "status")[1]
        self.assertIn("relay  : appNotRunning", out)
        self.assertNotIn(digits, out)
        self.write_json("relay-status.json", {"state": "online", "detail": "", "pid": os.getpid()})
        r = json.loads(self.cli("mobile", "status", "--json")[1])
        self.assertEqual((r["relay"]["state"], r["relay"]["appId"], r["server"]["running"]), ("online", "1234…9012", False))
        self.cli("config", "unset", "relay.appId")
        self.assertIn("relay  : off", self.cli("mobile", "status")[1])


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("xcrun"), "needs swiftc and CryptoKit (macOS)")
class RelayCoreTest(MobileServerTest):
    """Sources/RelayCore.swift against the real server."""

    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.mkdtemp(prefix="relay-driver-")
        cls.exe = os.path.join(cls.build, "driver")
        p = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-o", cls.exe,
                            os.path.join(ROOT, "Sources", "RelayCore.swift"),
                            os.path.join(ROOT, "tests", "relay_driver.swift")],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
        if p.returncode != 0:
            raise AssertionError(p.stdout.decode("utf-8", "replace"))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.build, ignore_errors=True)

    def setUp(self):
        MobileServerTest.setUp(self)
        r = self.pair()
        self.device, self.key = r["deviceId"], base64.b64decode(r["relay"]["key"])
        self.driver = self.start(self.port)

    def start(self, port):
        p = subprocess.Popen([self.exe, os.path.join(self.home, "mobile-devices.json"), str(port),
                              os.path.join(self.home, "relay-seen.json")], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.addCleanup(lambda: (p.stdin.close(), p.wait(timeout=10), p.stdout.close()))
        return p

    def aad(self, direction, msg, part, total):
        return ("dwr1|%s|%s|%s|%d|%d" % (direction, self.device, msg, part, total)).encode()

    def envelope(self, plain, msg=None, part=0, total=1, key=None):
        msg = msg or os.urandom(16).hex()
        nonce = os.urandom(12)
        sealed = aesgcm.seal(key or self.key, nonce, plain, self.aad("up", msg, part, total))
        return msg, json.dumps({"v": 1, "d": self.device, "i": msg, "p": part, "n": total,
                                "iv": base64.b64encode(nonce).decode(), "c": base64.b64encode(sealed).decode()})

    def plain(self, method, path, body=None, ts=None, token=None):
        return json.dumps({"t": "req", "ts": int((ts or time.time()) * 1000), "method": method, "path": path,
                           "token": token or self.token, "body": body}).encode()

    def feed(self, line):
        """Give the driver one input; → (published messages, accepted)."""
        self.driver.stdin.write((json.dumps(line) + "\n").encode())
        self.driver.stdin.flush()
        out = []
        while True:
            o = json.loads(self.driver.stdout.readline().decode())
            if "done" in o:
                return out, o["done"]
            out.append(o)

    def decrypt(self, published, msg=None):
        parts = []
        for m in published:
            self.assertEqual(m["to"], "phone-" + self.device)
            self.assertLessEqual(len(m["text"].encode()), 32768)
            e = json.loads(m["text"])
            if msg:
                self.assertEqual(e["i"], msg)
            parts.append((e["p"], aesgcm.open_(self.key, base64.b64decode(e["iv"]), base64.b64decode(e["c"]),
                                              self.aad("down", e["i"], e["p"], e["n"]))))
        return json.loads(b"".join(p for _, p in sorted(parts)).decode())

    def send(self, envelope, sender=None):
        return self.feed({"from": sender or "phone-" + self.device, "text": envelope})

    def call(self, method, path, body=None, **kw):
        msg, env = self.envelope(self.plain(method, path, body, **kw))
        out, _ = self.send(env)
        return self.decrypt(out, msg)

    def test_forwarded_to_the_server_and_back(self):
        r = self.call("GET", "/api/mobile/home")
        self.assertEqual((r["t"], r["status"], r["body"]["profile"]), ("res", 200, "developer"))
        r = self.call("POST", "/api/mobile/pm/send", {"text": "halo dari luar", "via": "text"})
        self.assertEqual((r["status"], r["body"]["state"]), (200, "sent"))
        self.assertIn("halo dari luar", self.dry_log())
        self.assertEqual(self.call("GET", "/api/mobile/tasks?status=review")["body"]["items"][0]["id"], "2")
        self.assertEqual(self.call("GET", "/api/mobile/home", token="wrong")["status"], 401)

    def test_replays_forgeries_and_forbidden_paths(self):
        _, env = self.envelope(self.plain("POST", "/api/mobile/timer", {"action": "start", "minutes": 5}))
        out, accepted = self.send(env)
        self.assertEqual((len(out), accepted), (1, True))
        core.timer_command("reset")
        self.assertEqual(self.send(env), ([], False))                      # replay
        self.driver = self.start(self.port)
        self.assertEqual(self.send(env), ([], False))                      # also after a restart
        self.assertEqual(core.timer_state()["state"], "idle")
        fresh = self.envelope(self.plain("GET", "/api/mobile/home"))[1]
        self.assertEqual(self.send(fresh, sender="phone-ffffffffffff"), ([], False))
        self.assertEqual(self.send(self.envelope(self.plain("GET", "/api/mobile/home"), key=os.urandom(32))[1]), ([], False))
        broken = json.loads(fresh)
        broken["i"] = "0" * 32                                              # header changed: AAD no longer matches
        self.assertEqual(self.send(json.dumps(broken)), ([], False))
        self.assertEqual(self.call("GET", "/api/mobile/home", ts=time.time() - 3600)["status"], 409)
        for path in ("/api/state", "/api/mobile/pair", "/api/mobile/relay", "/api/mobile/events"):
            self.assertEqual(self.call("GET", path)["body"]["error"], "relay_forbidden", path)

    def test_chunks_both_ways(self):
        for n in range(500):
            core.audit_add("Area", "Tugas panjang %03d " % n + "x" * 80, "Sedang", "10", "")
        msg = os.urandom(16).hex()
        whole = self.plain("POST", "/api/mobile/pm/send", {"text": "y" * 19000, "pad": "z" * 20000})
        pieces = [whole[i:i + 20000] for i in range(0, len(whole), 20000)]
        self.assertEqual(len(pieces), 2)
        self.assertEqual(self.send(self.envelope(pieces[1], msg, 1, 2)[1]), ([], False))
        out, accepted = self.send(self.envelope(pieces[0], msg, 0, 2)[1])
        self.assertEqual((accepted, self.decrypt(out, msg)["status"]), (True, 200))
        msg, env = self.envelope(self.plain("GET", "/api/mobile/tasks"))
        out, _ = self.send(env)
        self.assertGreater(len(out), 1)
        self.assertEqual(len(self.decrypt(out, msg)["body"]["items"]), 502)

    def test_revoked_phone_server_down_and_notices(self):
        out, _ = self.feed({"notify": [{"id": "perm-1", "kind": "agentPermission", "title": "Izin"}]})
        ev = self.decrypt(out)
        self.assertEqual((ev["t"], ev["event"], ev["data"]["id"]), ("event", "action", "perm-1"))
        self.driver = self.start(1)                                         # nothing listens there
        self.assertEqual(self.call("GET", "/api/mobile/home")["body"]["error"], "server_down")
        mobile.revoke(self.device)
        self.assertEqual(self.send(self.envelope(self.plain("GET", "/api/mobile/home"))[1]), ([], False))


if __name__ == "__main__":
    unittest.main()
