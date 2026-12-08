"""Ngobrol (deskwidgets/voice_call.py): text that is said aloud, turns → one utterance per PM answer, filler,
heartbeat / time limit, usage, and the HTTP endpoints. No Agora and no audio: the bot is a file, `say` is not run."""

import os
import time
import unittest

from test_mobile import MobileServerTest
from test_voice import APP_CERT, VoiceBase

from deskwidgets import core, voice_agora as va, voice_call as vc


class SpokenTextTest(unittest.TestCase):
    def test_markdown_code_tables_and_urls_are_not_read(self):
        t = vc.spoken_text("## Hasil\n\n**PR #12** sudah *dibuka*: [lihat](https://github.com/a/b/pull/12) ✅\n"
                           "- lint `ok`\n- tes lulus\n\n| # | Tugas |\n|---|---|\n| 1 | RAHASIA |\n\n"
                           "```bash\nrm -rf build\n```\nhttps://example.com/x?y=1")
        for gone in ("**", "`", "|", "RAHASIA", "rm -rf", "http", "✅", "#", "["):
            self.assertNotIn(gone, t)
        self.assertEqual(t, "Hasil. PR nomor 12 sudah dibuka: lihat. lint ok. tes lulus. Detail ada di layar.")

    def test_plain_answer_is_unchanged(self):
        self.assertEqual(vc.spoken_text("Sudah beres, tidak ada yang gagal."), "Sudah beres, tidak ada yang gagal.")
        self.assertEqual(vc.spoken_text("File voice_call.py sudah diubah"), "File voice_call.py sudah diubah")

    def test_long_answers_are_cut_at_a_sentence(self):
        t = vc.spoken_text("Kalimat nomor satu cukup panjang. " * 40)
        self.assertTrue(t.endswith("panjang. Detail ada di layar."), t)
        self.assertLessEqual(len(t), vc.MAX_SPOKEN + len(vc.ON_SCREEN) + 2)
        t = vc.spoken_text("kata " * 400)
        self.assertTrue(t.endswith("kata. Detail ada di layar."), t[-60:])

    def test_nothing_to_read(self):
        for empty in ("", "```\nx\n```", "🎉", None):
            self.assertEqual(vc.spoken_text(empty), "Jawabannya ada di layar.")

    def test_say_commands_cannot_be_smuggled_in(self):
        self.assertNotIn("[[", vc.spoken_text("halo [[slnc 600000]] dunia"))


class CallBase(VoiceBase):
    def bot(self, sdk="4.6.4", pid=None, **more):
        self.write_json("voice-bot.json", dict({"pid": pid or os.getpid(), "sdk": sdk, "state": "idle"}, **more))

    def ready(self, **agora):
        self.configure(**agora)
        self.bot()

    def call(self):
        return self.read_json("voice-call.json")

    def patch_call(self, **kv):
        self.write_json("voice-call.json", dict(self.call(), **kv))


class CallTest(CallBase, MobileServerTest):
    def setUp(self):
        MobileServerTest.setUp(self)
        self.hub.stopped.set()          # the tests drive the tick themselves
        self.hub.thread.join(2)

    def tearDown(self):
        self.restore()
        MobileServerTest.tearDown(self)

    def start(self):
        self.ready()
        self.pair()
        st, r = self.m("POST", "/voice/call")
        self.assertEqual((st, r["mode"]), (200, "agora"), r)
        return r

    def send(self, text="status PR berapa?", **more):
        st, r = self.m("POST", "/pm/send", dict({"text": text, "via": "voice"}, **more))
        self.assertEqual(st, 200, r)
        return r

    def test_not_available_without_the_app_or_the_sdk(self):
        self.configure()
        self.pair()
        st, r = self.m("POST", "/voice/call")
        self.assertEqual((st, r["mode"], r["reason"]), (200, "device", "appNotRunning"))
        self.bot(sdk="")
        self.assertEqual(self.m("POST", "/voice/call")[1]["reason"], "noSDK")
        self.assertEqual(self.m("GET", "/voice/config")[1]["call"]["reason"], "noSDK")
        self.bot()
        self.assertTrue(self.m("GET", "/voice/config")[1]["call"]["available"])
        self.assertEqual(self.fake.calls, [])
        self.assertFalse(os.path.exists(vc.call_path()))

    def test_start_gives_tokens_and_starts_stt(self):
        r = self.start()
        self.assertEqual((r["voiceBot"]["uid"], r["maxSeconds"], r["heartbeatSec"], r["heartbeatTimeoutSec"]),
                         (vc.BOT_UID, 900, 15, 60))
        p = va.parse_token(r["token"])
        self.assertEqual((p["channel"], p["uid"]), (r["channel"], str(r["uid"])))
        self.assertGreater(p["expire"], 900)
        c = self.call()
        bot = va.parse_token(c["botToken"])
        self.assertEqual((bot["channel"], bot["uid"]), (r["channel"], str(vc.BOT_UID)))
        self.assertNotIn(c["botToken"], repr(r))
        self.assertNotIn(APP_CERT, repr(r) + repr(c))
        self.assertEqual(c["tts"], {"voice": "Damayanti", "rate": 0})
        rc = self.fake.calls[0][2]
        self.assertEqual(rc["rtcConfig"]["subscribeAudioUids"], [str(r["uid"])])      # the bot is not transcribed
        self.assertEqual(rc["maxIdleTime"], vc.STT_IDLE_SEC)
        if os.name == "posix":
            self.assertEqual(os.stat(vc.call_path()).st_mode & 0o077, 0)
        # a call is not a push-to-talk session
        self.assertEqual(self.m("POST", "/voice/session/%s/end" % r["callId"])[0], 404)

    def test_quota_caps_the_call(self):
        self.ready(freeMinutes=40, switchAtRemaining=1)
        self.write_json("voice-usage.json", {"stt": {"seconds": 35 * 60, "sessions": 1}})
        self.pair()
        self.assertEqual(self.m("POST", "/voice/call")[1]["maxSeconds"], 300)

    def test_a_new_call_replaces_the_old_one(self):
        first = self.start()
        st, second = self.m("POST", "/voice/call")
        self.assertNotEqual(first["callId"], second["callId"])
        self.assertTrue(any(u.endswith("/leave") for _, u, _, _ in self.fake.calls))
        self.assertEqual(self.call()["id"], second["callId"])
        self.assertEqual(self.m("POST", "/voice/call/%s/heartbeat" % first["callId"])[0], 404)

    def test_voice_messages_in_a_call_are_tagged_for_the_pm(self):
        self.ready()
        self.pair()
        self.send("di luar panggilan")
        self.assertNotIn(vc.TAG, self.dry_log())
        self.m("POST", "/voice/call")
        r = self.send("halo PM", item="1")
        self.assertIn("[Widget Audit #1] [HP · suara] halo PM", self.dry_log())
        self.assertEqual(r["callId"], self.call()["id"])
        self.send("diketik", via="text")
        self.assertNotIn("[HP · suara] diketik", self.dry_log())
        mine = [m["text"] for m in self.m("GET", "/pm/messages")[1]["items"] if m["from"] == "me"]
        self.assertEqual(mine, ["di luar panggilan", "halo PM", "diketik"])

    def test_each_answer_is_said_once(self):
        core.reply("balasan lama", env_origin=False)
        self.start()
        core.reply("sebelum ada yang bertanya", env_origin=False)
        vc.process()
        self.assertEqual(self.call()["queue"], [])
        self.send()
        vc.process()
        self.assertEqual(self.call()["queue"], [])
        core.reply("Ada **dua** PR terbuka.", env_origin=False)
        for _ in range(3):
            vc.process()
        q = self.call()["queue"]
        self.assertEqual([(u["kind"], u["text"]) for u in q], [("reply", "Ada dua PR terbuka.")])
        self.assertEqual(q[0]["id"], "u-" + q[0]["replyTo"])
        self.assertIsNone(self.call()["waiting"])
        self.send("yang mana?")
        core.reply("Yang pertama.", env_origin=False)
        vc.process()
        self.assertEqual([u["text"] for u in self.call()["queue"]], ["Ada dua PR terbuka.", "Yang pertama."])

    def test_only_messages_of_this_conversation(self):
        turns = [{"pane": "w1:p1", "item": "1"}]
        self.assertTrue(vc._related({"kind": "reply"}, turns))
        self.assertTrue(vc._related({"kind": "reply", "pane": "w1:p1"}, turns))
        self.assertFalse(vc._related({"kind": "reply", "pane": "w9:p9"}, turns))
        self.assertFalse(vc._related({"kind": "reply", "item": "2"}, turns))
        self.assertTrue(vc._related({"title": "Selesai", "item": "1"}, turns))
        self.assertTrue(vc._related({"title": "Selesai", "pane": "w1:p1"}, turns))
        self.assertFalse(vc._related({"title": "PR lain"}, turns))            # a notify needs a positive match
        self.assertFalse(vc._related({"title": "PR lain"}, [{"pane": "", "item": ""}]))

    def test_notify_of_the_task_is_said_with_its_title(self):
        self.start()
        self.send(item="1")
        core.notify("PR dibuka", "app#12 menunggu review", item="1", env_origin=False)
        core.notify("Kabar lain", "bukan soal ini", item="2", env_origin=False)
        vc.process()
        self.assertEqual([u["text"] for u in self.call()["queue"]], ["PR dibuka. app nomor 12 menunggu review"])

    def test_filler_once_while_the_pm_works(self):
        self.start()
        self.send()
        now = time.time()
        vc.process(now + 1)
        self.assertEqual(self.call()["queue"], [])
        vc.process(now + 4)
        vc.process(now + 20)
        self.send("halo?")                 # still waiting: no second filler
        vc.process(now + 40)
        self.assertEqual([(u["kind"], u["text"]) for u in self.call()["queue"]], [("filler", vc.FILLER_TEXT)])

    def test_filler_can_be_off(self):
        self.ready()
        core.save_config(dict(core.load_config(), voice={"call": {"filler": False, "maxMinutes": 5},
                                                         "tts": {"voice": "Samantha", "rate": 200}}))
        self.pair()
        self.assertEqual(self.m("POST", "/voice/call")[1]["maxSeconds"], 300)
        self.assertEqual(self.call()["tts"], {"voice": "Samantha", "rate": 200})
        self.send()
        vc.process(time.time() + 10)
        self.assertEqual(self.call()["queue"], [])

    def test_heartbeat_keeps_it_alive_and_silence_ends_it(self):
        cid = self.start()["callId"]
        self.patch_call(heartbeatTs=time.time() - 50)
        st, r = self.m("POST", "/voice/call/%s/heartbeat" % cid)
        self.assertEqual((st, r["state"], r["bot"]["state"], r["speaking"], r["waiting"]),
                         (200, "active", "joining", None, False))
        self.assertIsNone(vc.tick())
        self.assertIsNone(vc.tick(time.time() + 59))
        usage = self.read_json("voice-usage.json")
        usage["open"][cid]["startedTs"] = time.time() - 200
        self.write_json("voice-usage.json", usage)
        self.patch_call(startedTs=time.time() - 200, heartbeatTs=time.time() - 100)
        ended = vc.tick()
        self.assertEqual((ended["state"], ended["reason"]), ("ended", "timeout"))
        self.assertAlmostEqual(ended["seconds"], 160, delta=2)      # until it was given up on, not until now
        self.assertTrue(self.fake.calls[-1][1].endswith("/agents/agent-1/leave"))
        c = self.call()
        self.assertEqual((c["state"], "botToken" in c), ("ended", False))
        u = self.read_json("voice-usage.json")
        self.assertAlmostEqual(u["stt"]["seconds"], 160, delta=2)
        self.assertAlmostEqual(list(u["rtc"].values())[0]["seconds"], 320, delta=4)     # phone + bot
        self.assertEqual(u["open"], {})
        st, r = self.m("POST", "/voice/call/%s/heartbeat" % cid)
        self.assertEqual((st, r["state"], r["reason"]), (200, "ended", "timeout"))

    def test_time_limit(self):
        self.start()
        self.patch_call(expiresTs=time.time() - 1)
        self.assertEqual(vc.tick()["reason"], "limit")
        self.assertIsNone(vc.tick())

    def test_end_interrupt_and_status(self):
        cid = self.start()["callId"]
        self.send()
        core.reply("jawaban panjang", env_origin=False)
        vc.process()
        self.bot(callId=cid, state="joined", speaking={"id": "u-1", "text": "jawaban", "kind": "reply", "callId": cid})
        st, r = self.m("GET", "/voice/call/%s" % cid)
        self.assertEqual((r["bot"]["state"], r["speaking"]["text"]), ("joined", "jawaban"))
        st, r = self.m("POST", "/voice/call/%s/interrupt" % cid)
        self.assertEqual((st, self.call()["queue"], self.call()["interruptSeq"]), (200, [], 1))
        st, r = self.m("POST", "/voice/call/%s/end" % cid)
        self.assertEqual((st, r["state"], r["reason"]), (200, "ended", "ended"))
        self.assertIn("usedMinutes", r["usage"])
        self.assertEqual(self.m("POST", "/voice/call/%s/end" % cid)[0], 200)            # repeating is safe
        self.assertEqual(self.read_json("voice-usage.json")["stt"]["sessions"], 1)
        self.assertEqual(self.m("POST", "/voice/call/ffff/end")[0], 404)
        self.assertEqual(self.m("GET", "/voice/call/%s/end" % cid)[0], 404)
        self.assertEqual(self.m("POST", "/voice/call/%s/heartbeat" % cid, token="x")[0], 401)
        self.pair("HP lain")
        self.assertEqual(self.m("POST", "/voice/call/%s/heartbeat" % cid)[0], 404)

    def test_speaking_events_for_the_phone(self):
        q = self.hub.subscribe(mobile_client=True)
        say = {"id": "u-1", "text": "halo", "kind": "reply", "callId": "c1"}
        self.bot(speaking=say)
        self.hub._speaking_changed()
        self.hub._speaking_changed()
        self.bot(speaking=None)
        self.hub._speaking_changed()
        got = [q.get_nowait() for _ in range(q.qsize())]
        self.assertEqual(len(got), 2)
        self.assertTrue(got[0].startswith("event: pmSpeaking\n") and '"state": "start"' in got[0], got)
        self.assertIn('"state": "end"', got[1])


if __name__ == "__main__":
    unittest.main()
