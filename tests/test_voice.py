"""Voice: Agora AccessToken2, the agora/device decision, STT session start/stop and the usage log (STT total, RTC per month)."""

import datetime
import os
import time
import unittest

from helpers import DataDirTest
from test_mobile import MobileServerTest

from deskwidgets import core, voice_agora as va

APP_ID = "970CA35de60c44645bbae8a215061b33"
APP_CERT = "5CFd2fd1755d40ecb72977518be15d3b"
CHANNEL = "7d72365eb983485397e3e3f9d460bdda"


class TokenTest(unittest.TestCase):
    """Fixed vectors of Agora's own test suite (AgoraIO/Tools, DynamicKey/AgoraDynamicKey/python3/test/
    AccessToken2Test.py: issue_ts 1111111, salt 1, expire 600, join-channel privilege)."""

    def test_official_vector_uid(self):
        t = va.build_rtc_token(APP_ID, APP_CERT, CHANNEL, 2882341273, 600, {va.PRIV_JOIN: 600}, issue_ts=1111111, salt=1)
        self.assertEqual(t, "007eJxTYBBbsMMnKq7p9Hf/HcIX5kce9b518kCiQgSr5Zrp4X1Tu6UUGCzNDZwdjU1TUs0Mkk1MzExMk5ISUy0SjQxNDcwMk4yN"
                            "3b8IMEQwMTAwMoAwBIL4CgzmKeZGxmamqUmWFsYmFqbGluapxqnGaZYpJmYGSSkpiVwMRhYWRsYmhkbmxgDCaiTj")

    def test_official_vector_uid_0(self):
        t = va.build_rtc_token(APP_ID, APP_CERT, CHANNEL, 0, 600, {va.PRIV_JOIN: 600}, issue_ts=1111111, salt=1)
        self.assertEqual(t, "007eJxTYLhzZP08Lxa1Pg57+TcXb/3cZ3wi4V6kbpbOog0G2dOYk20UGCzNDZwdjU1TUs0Mkk1MzExMk5ISUy0SjQxNDcwMk4yN"
                            "3b8IMEQwMTAwMoAwBIL4CgzmKeZGxmamqUmWFsYmFqbGluapxqnGaZYpJmYGSSkpiQwMADacImo=")

    def test_default_privileges_round_trip(self):
        t = va.build_rtc_token(APP_ID, APP_CERT, "dw-abc", 4242, 600)
        p = va.parse_token(t)
        self.assertEqual((p["appId"], p["channel"], p["uid"], p["expire"]), (APP_ID, "dw-abc", "4242", 600))
        self.assertEqual(p["privileges"], {va.PRIV_JOIN: 600, va.PRIV_AUDIO: 600, va.PRIV_DATA: 600})
        self.assertTrue(va.verify_token(t, APP_CERT))
        self.assertFalse(va.verify_token(t, APP_CERT[::-1]))
        self.assertNotEqual(t, va.build_rtc_token(APP_ID, APP_CERT, "dw-abc", 4242, 600))     # random salt

    def test_bad_credentials(self):
        for app, cert in (("short", APP_CERT), (APP_ID, ""), ("z" * 32, APP_CERT)):
            with self.assertRaises(core.DeskError):
                va.build_rtc_token(app, cert, "c", 1)
        with self.assertRaises(core.DeskError):
            va.parse_token("006abc")


class FakeAgora(object):
    def __init__(self):
        self.calls = []
        self.status = 200
        self.body = {"agent_id": "agent-1", "create_ts": 1, "status": "RUNNING"}

    def __call__(self, method, url, body, auth, timeout=8):
        self.calls.append((method, url, body, auth))
        if url.endswith("/leave"):
            return 200, {}
        return self.status, self.body


class VoiceBase(object):
    def configure(self, mode=0o600, **agora):
        self.write_json("config.json", {"version": 2, "terminal": {"backend": "tmux", "target": "pm:0.0"},
                                        "agora": dict({"appId": APP_ID}, **agora)})
        self.write_json("agora-secrets.json", {"appCertificate": APP_CERT, "customerId": "cid", "customerSecret": "csecret"})
        os.chmod(os.path.join(self.home, "agora-secrets.json"), mode)
        self.fake = FakeAgora()
        va.HTTP = self.fake

    def restore(self):
        va.HTTP = va._http


class DecideTest(VoiceBase, DataDirTest):
    def tearDown(self):
        self.restore()
        DataDirTest.tearDown(self)

    def test_not_configured_is_device_mode(self):
        d = va.decide()
        self.assertEqual((d["mode"], d["agoraAvailable"], d["reason"]), ("device", False, "notConfigured"))
        self.assertEqual((d["usage"]["usedMinutes"], d["usage"]["freeMinutes"], d["usage"]["switchAtRemaining"]),
                         (0.0, 300, 30))
        self.assertEqual((d["usage"]["scope"], d["usage"]["resetAt"]), ("total", None))
        self.assertEqual(va.start_session("dev1")["mode"], "device")
        self.assertFalse(os.path.exists(os.path.join(self.home, "agora-secrets.json")))

    def test_configured_is_agora_mode(self):
        self.configure()
        d = va.decide()
        self.assertEqual((d["mode"], d["agoraAvailable"]), ("agora", True))
        self.assertNotIn("reason", d)

    @unittest.skipUnless(os.name == "posix", "file modes")
    def test_secrets_must_be_private(self):
        self.configure(mode=0o644)
        d = va.decide()
        self.assertEqual((d["mode"], d["reason"]), ("device", "notConfigured"))
        self.assertIn("600", d["detail"])

    def test_missing_pieces(self):
        self.configure()
        self.write_json("agora-secrets.json", {"appCertificate": APP_CERT})
        os.chmod(os.path.join(self.home, "agora-secrets.json"), 0o600)
        self.assertEqual(va.decide()["reason"], "notConfigured")       # no REST credentials → nothing can transcribe
        self.configure(enabled=False)
        self.assertEqual(va.decide()["reason"], "notConfigured")

    def test_session_and_usage(self):
        self.configure()
        s = va.start_session("dev1")
        self.assertEqual((s["mode"], s["appId"]), ("agora", APP_ID))
        self.assertTrue(s["channel"].startswith("dw-"))
        for k in ("sessionId", "token", "uid", "expiresAt", "stt"):
            self.assertIn(k, s)
        self.assertNotIn(APP_CERT, repr(s))
        self.assertNotIn("csecret", repr(s))
        p = va.parse_token(s["token"])
        self.assertEqual((p["channel"], p["uid"]), (s["channel"], str(s["uid"])))
        self.assertTrue(va.verify_token(s["token"], APP_CERT))
        method, url, body, auth = self.fake.calls[0]
        self.assertEqual((method, url, auth), ("POST", "https://api.agora.io/api/speech-to-text/v1/projects/%s/join" % APP_ID,
                                               "cid:csecret"))
        self.assertEqual(body["languages"], ["id-ID"])
        rc = body["rtcConfig"]
        self.assertEqual((rc["channelName"], rc["pubBotUid"], rc["subscribeAudioUids"]),
                         (s["channel"], str(s["stt"]["botUid"]), [str(s["uid"])]))
        self.assertNotEqual(s["stt"]["botUid"], s["uid"])
        self.assertEqual(va.parse_token(rc["pubBotToken"])["uid"], str(s["stt"]["botUid"]))
        # the phone cannot claim more than the session's real age; unknown ids are refused
        r = va.end_session(s["sessionId"], 9999)
        self.assertTrue(r["seconds"] <= 3)
        self.assertEqual(self.fake.calls[-1][:2], ("POST", "https://api.agora.io/api/speech-to-text/v1/projects/%s/agents/agent-1/leave" % APP_ID))
        with self.assertRaises(core.DeskError):
            va.end_session(s["sessionId"], 1)
        u = self.read_json("voice-usage.json")
        self.assertEqual((u["stt"]["sessions"], list(u["rtc"].values())[0]["sessions"]), (1, 1))
        self.assertNotIn("months", u)
        self.assertEqual(u["open"], {})

    def test_free_minutes_are_a_total_and_old_monthly_logs_are_summed(self):
        self.configure()
        this = datetime.datetime.now().strftime("%Y-%m")
        self.write_json("voice-usage.json", {"months": {"2020-01": {"seconds": 600, "sessions": 9},
                                                        this: {"seconds": 90, "sessions": 2}},
                                             "open": {"old": {"startedTs": time.time() - 3600, "month": this}}})
        u = va.usage()
        self.assertEqual(u["usedMinutes"], 21.5)          # both months + a forgotten session counted as 600 s
        self.assertEqual((u["rtc"]["month"], u["rtc"]["usedMinutes"]), (this, 11.5))    # RTC stays per month
        d = self.read_json("voice-usage.json")
        self.assertEqual((d["stt"], d["open"], "months" in d), ({"seconds": 1290.0, "sessions": 12}, {}, False))
        self.assertEqual(va.usage()["usedMinutes"], 21.5)                               # migrated once
        # an older server that is still running writes the monthly format again: it is added, not lost
        self.write_json("voice-usage.json", dict(d, months={this: {"seconds": 60, "sessions": 1}}))
        self.assertEqual(va.usage()["usedMinutes"], 22.5)
        next_year = datetime.datetime.now() + datetime.timedelta(days=366)
        later = va.usage(now=next_year)
        self.assertEqual((later["usedMinutes"], later["rtc"]["usedMinutes"]), (22.5, 0.0))

    def test_low_quota_switches_to_device(self):
        self.configure(freeMinutes=100, switchAtRemaining=20)
        self.write_json("voice-usage.json", {"stt": {"seconds": 79 * 60, "sessions": 5}})
        self.assertEqual(va.decide()["mode"], "agora")     # 21 minutes left
        self.write_json("voice-usage.json", {"months": {"2020-01": {"seconds": 81 * 60, "sessions": 5}}})
        d = va.decide()
        self.assertEqual((d["mode"], d["reason"], d["agoraAvailable"]), ("device", "quota", False))
        self.assertEqual(va.start_session()["reason"], "quota")
        self.assertEqual(self.fake.calls, [])

    def test_agora_error_falls_back_and_cools_down(self):
        self.configure()
        self.fake.status, self.fake.body = 401, {"detail": "invalid credentials", "reason": "Unauthorized"}
        s = va.start_session()
        self.assertEqual((s["mode"], s["reason"]), ("device", "error"))
        self.assertIn("401", s["detail"])
        self.fake.status, self.fake.body = 200, {"agent_id": "a2", "status": "RUNNING"}
        self.assertEqual((va.decide()["mode"], va.decide()["reason"]), ("device", "error"))    # cooling down
        self.assertEqual(len(self.fake.calls), 1)
        va.clear_error()
        self.assertEqual(va.start_session()["mode"], "agora")

    def test_network_failure_falls_back(self):
        self.configure()
        self.fake.status, self.fake.body = 0, "timed out"
        self.assertEqual(va.start_session()["reason"], "error")

    def test_bad_app_id(self):
        self.configure(appId="not-hex")
        self.assertEqual(va.decide()["reason"], "notConfigured")


class VoiceEndpointTest(VoiceBase, MobileServerTest):
    def tearDown(self):
        self.restore()
        MobileServerTest.tearDown(self)

    def test_device_mode_without_credentials(self):
        self.pair()
        st, c = self.m("GET", "/voice/config")
        self.assertEqual((st, c["mode"], c["agoraAvailable"], c["reason"]), (200, "device", False, "notConfigured"))
        self.assertEqual(sorted(c["usage"]), ["freeMinutes", "resetAt", "rtc", "scope", "switchAtRemaining", "usedMinutes"])
        self.assertEqual((c["call"]["available"], c["call"]["reason"], c["call"]["maxMinutes"]), (False, "notConfigured", 15))
        st, s = self.m("POST", "/voice/session")
        self.assertEqual((st, s["mode"], s["reason"]), (200, "device", "notConfigured"))
        self.assertEqual(self.m("GET", "/voice/config", token="")[0], 401)

    def test_agora_session_over_http(self):
        self.configure()
        self.pair()
        self.assertEqual(self.m("GET", "/voice/config")[1]["mode"], "agora")
        st, s = self.m("POST", "/voice/session")
        self.assertEqual((st, s["mode"]), (200, "agora"))
        self.assertTrue(va.verify_token(s["token"], APP_CERT))
        st, r = self.m("POST", "/voice/session/%s/end" % s["sessionId"], {"seconds": 1})
        self.assertEqual((st, r["ok"]), (200, True))
        self.assertIn("usedMinutes", r["usage"])
        st, r = self.m("POST", "/voice/session/%s/end" % s["sessionId"], {"seconds": 1})
        self.assertEqual((st, r["error"]), (404, "not_found"))


if __name__ == "__main__":
    unittest.main()
