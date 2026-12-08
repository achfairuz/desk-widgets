import Foundation

// MARK: - `--selftest voice`: bot "suara PM" tanpa Agora — `say` → PCM → tujuan audio tiruan

enum VoiceSelfTest {
    final class FakeSink: VoiceSink {
        var onState: ((String, String) -> Void)?
        var joined: [String] = []
        var frames: [Data] = []
        var messages: [[String: Any]] = []
        var left = 0
        func join(appId: String, channel: String, token: String, uid: UInt) { joined.append("\(channel)#\(uid)") }
        func push(_ frame: Data) { frames.append(frame) }
        func send(_ message: Data) {
            if let o = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any] { messages.append(o) }
        }
        func leave() { left += 1 }
    }

    static func run() -> Int32 {
        var bad = 0
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "ok  " : "GAGAL") \(what)"); if !ok { bad += 1 } }

        let speech = VoiceAudio.synthesize("Halo, ini suara PM. -v bukan opsi.", voice: "Damayanti", rate: 0) ?? Data()
        let seconds = Double(speech.count) / Double(VoiceAudio.sampleRate * 2)
        check(seconds > 1 && seconds < 15, String(format: "say → PCM 16 kHz mono (%.1f dtk)", seconds))
        check(speech.contains { $0 != 0 }, "PCM tidak hening")
        check(VoiceAudio.pcm(wav: Data("bukan wav".utf8)) == nil, "bukan WAV ditolak")

        var sinks: [FakeSink] = []
        var alive = true
        var synthesized: [String] = []
        let core = VoiceBotCore(
            makeSink: { let s = FakeSink(); sinks.append(s); return s },
            synth: { text, voice, rate, done in
                synthesized.append(text)
                done(VoiceAudio.synthesize(text, voice: voice, rate: rate))
            },
            serverAlive: { _ in alive })
        var now = Date()
        func file(_ queue: [[String: Any]], id: String = "c1", state: String = "active", interrupt: Int = 0,
                  heartbeat: Double? = nil) -> VoiceCall? {
            VoiceCall(["id": id, "state": state, "appId": "app", "channel": "dwc-\(id)", "botToken": "tok", "botUid": 90,
                       "tts": ["voice": "Damayanti", "rate": 0], "heartbeatTs": heartbeat ?? now.timeIntervalSince1970,
                       "heartbeatTimeout": 60, "expiresTs": now.timeIntervalSince1970 + 600, "serverPid": 42,
                       "interruptSeq": interrupt, "queue": queue])
        }
        func item(_ id: String, _ text: String, kind: String = "reply", age: Double = 0) -> [String: Any] {
            ["id": id, "replyTo": kind == "reply" ? "m-" + id : "", "kind": kind, "text": text, "ts": now.timeIntervalSince1970 - age]
        }
        func play(_ seconds: Double = 20) {
            let end = now.addingTimeInterval(seconds)
            while now < end && core.status.speaking != nil { core.pump(now: now); now.addTimeInterval(0.01) }
        }

        let old = item("old", "sudah basi", age: 120)
        core.update(file([old]), now: now)
        check(sinks.count == 1 && sinks[0].joined == ["dwc-c1#90"] && core.status.state == "joining", "join channel sebagai bot")
        let a = item("a", "Ada dua PR terbuka.")
        core.update(file([old, a]), now: now)
        check(synthesized.isEmpty, "belum bicara sebelum tersambung")
        core.sinkState(sinks[0], "joined", "", now: now)
        core.update(file([old, item("f", "Sebentar, saya kerjakan.", kind: "filler"), a]), now: now)
        check(synthesized == ["Ada dua PR terbuka."], "ucapan basi dan filler yang sudah terjawab dilewati")
        check(core.status.speaking?.id == "a" && sinks[0].messages.last?["state"] as? String == "start"
              && sinks[0].messages.last?["text"] as? String == "Ada dua PR terbuka.", "pmSpeaking start + teks ke HP")
        core.pump(now: now)
        check(sinks[0].frames.count == VoiceBotCore.leadFrames, "frame didorong sesuai waktu, bukan sekaligus")
        for _ in 0..<100 { now.addTimeInterval(0.01); core.pump(now: now) }
        check(abs(sinks[0].frames.count - 105) <= 1, "±100 frame per detik (\(sinks[0].frames.count))")
        play()
        let expected = Data(count: VoiceAudio.leadBytes)
            + (VoiceAudio.synthesize("Ada dua PR terbuka.", voice: "Damayanti", rate: 0) ?? Data())
            + Data(count: VoiceAudio.tailBytes)
        let pushed = sinks[0].frames.reduce(into: Data()) { $0.append($1) }
        check(sinks[0].frames.allSatisfy { $0.count == VoiceAudio.frameBytes }, "tiap frame 10 ms (320 byte)")
        check(pushed.count >= expected.count && pushed.count - expected.count < VoiceAudio.frameBytes
              && pushed.prefix(expected.count) == expected, "audio utuh sampai ke audio source")
        check(core.status.speaking == nil && sinks[0].messages.last?["state"] as? String == "end"
              && sinks[0].messages.last?["interrupted"] as? Bool == false, "pmSpeaking end")
        for _ in 0..<3 { core.update(file([old, a]), now: now) }
        check(synthesized.count == 1, "balasan yang sama hanya diucapkan sekali")

        let b = item("b", "Kalimat yang akan dipotong oleh pengguna.")
        core.update(file([a, b]), now: now)
        core.pump(now: now)
        core.update(file([], interrupt: 1), now: now)
        check(core.status.speaking == nil && sinks[0].messages.last?["interrupted"] as? Bool == true, "potong: berhenti bicara")
        let before = sinks[0].frames.count
        core.pump(now: now.addingTimeInterval(1))
        check(sinks[0].frames.count == before, "tidak ada audio sesudah dipotong")

        core.update(file([], state: "ended"), now: now)
        check(sinks[0].left == 1 && core.status == VoiceBotStatus(), "panggilan selesai: keluar channel")
        core.update(file([], id: "c2"), now: now)
        core.update(file([], id: "c2", heartbeat: now.timeIntervalSince1970 - 70), now: now)
        check(sinks.count == 2 && sinks[1].left == 1, "HP hilang > 60 dtk: keluar sendiri")
        core.update(file([], id: "c3"), now: now)
        alive = false
        core.update(file([], id: "c3"), now: now)
        check(sinks.count == 3 && sinks[2].left == 1, "server mati: keluar sendiri")
        alive = true
        core.update(file([], id: "c4"), now: now)
        for _ in 0..<6 {
            now.addTimeInterval(VoiceBotCore.joinTimeout + 1)
            core.update(file([], id: "c4"), now: now)
        }
        check(sinks.count == 3 + VoiceBotCore.maxAttempts && core.status.state == "error", "gagal tersambung: dicoba 3 kali lalu menyerah")
        core.update(nil, now: now)

        let long = VoiceUtterance(id: "x", replyTo: "y", kind: "reply", text: String(repeating: "é\"/", count: 600), ts: 0)
        let msg = VoiceBotCore.message(long, state: "start", interrupted: false)
        let decoded = (try? JSONSerialization.jsonObject(with: msg)) as? [String: Any]
        check(msg.count <= 1000 && decoded?["cut"] as? Bool == true, "pesan data stream ≤ 1 KB (\(msg.count) byte)")
        print("SDK Agora RTC: \(RtcSDK.version ?? "tidak ada di build ini")")
        return bad == 0 ? 0 : 1
    }
}
