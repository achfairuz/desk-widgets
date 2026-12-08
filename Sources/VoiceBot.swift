import Foundation
#if canImport(AgoraRtcKit)
import AgoraRtcKit
#endif

// MARK: - Ngobrol: bot "suara PM" di channel Agora RTC
//
// `deskctl serve --mobile` menulis voice-call.json (satu panggilan: channel, token bot, antrean ucapan; lihat
// deskwidgets/voice_call.py). App ini join channel sebagai bot, mengubah tiap ucapan jadi PCM dengan `say`, dan
// mendorongnya sebagai custom audio track. Tidak memakai mikrofon, tidak subscribe siapa pun, tidak membuka port.
// Yang sedang diucapkan dilaporkan ke HP lewat data stream dan ke server lewat voice-bot.json.
// Kontrak: docs/mobile-api.md bagian "Ngobrol".

enum VoiceAudio {
    static let sampleRate = 16000
    static let frameSamples = 160                           // 10 ms
    static let frameBytes = 320                             // mono, 16 bit
    // Di luar ucapan tidak ada yang dikirim, jadi tiap ucapan diapit hening supaya awal dan akhirnya tidak terpotong.
    static let leadBytes = frameBytes * 30                  // 300 ms
    static let tailBytes = frameBytes * 20                  // 200 ms

    /// Isi chunk "data" dari WAV PCM 16 kHz mono 16 bit (keluaran `say`); nil kalau formatnya lain.
    static func pcm(wav: Data) -> Data? {
        let b = [UInt8](wav)
        func tag(_ at: Int) -> String { String(decoding: b[at..<at + 4], as: UTF8.self) }
        func u16(_ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard b.count > 44, tag(0) == "RIFF", tag(8) == "WAVE" else { return nil }
        var at = 12, formatOK = false
        while at + 8 <= b.count {
            let name = tag(at), size = u32(at + 4), body = at + 8
            if name == "fmt ", body + 16 <= b.count {
                formatOK = u16(body) == 1 && u16(body + 2) == 1 && u32(body + 4) == sampleRate && u16(body + 14) == 16
            } else if name == "data" {
                guard formatOK else { return nil }
                return Data(b[body..<min(b.count, body + size)])
            }
            at = body + size + (size & 1)
        }
        return nil
    }

    /// `say` (suara bawaan macOS) → PCM. Teks lewat stdin, jadi tidak pernah dibaca sebagai opsi. Memblokir.
    static func synthesize(_ text: String, voice: String, rate: Int) -> Data? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("dw-say-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "--file-format=WAVE", "--data-format=LEI16@\(sampleRate)", "-o", out.path]
            + (rate > 0 ? ["-r", String(rate)] : []) + ["-f", "-"]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try? input.fileHandleForWriting.close()
        if done.wait(timeout: .now() + 30) == .timedOut { p.terminate(); return nil }
        guard p.terminationStatus == 0, let wav = try? Data(contentsOf: out), let data = pcm(wav: wav),
              !data.isEmpty else { return nil }
        return data
    }
}

/// Tujuan audio: channel Agora, atau tiruan di `--selftest voice`.
protocol VoiceSink: AnyObject {
    var onState: ((_ state: String, _ detail: String) -> Void)? { get set }    // joined | error
    func join(appId: String, channel: String, token: String, uid: UInt)
    func push(_ frame: Data)                                                   // 10 ms PCM
    func send(_ message: Data)                                                 // data stream ke HP
    func leave()
}

struct VoiceUtterance: Equatable {
    var id: String
    var replyTo: String
    var kind: String            // reply | filler
    var text: String
    var ts: TimeInterval
}

/// Panggilan aktif dari voice-call.json (nil = tidak ada yang perlu diikuti).
struct VoiceCall {
    var id, appId, channel, token, voice: String
    var uid: UInt
    var rate: Int
    var heartbeat, heartbeatTimeout, expires: TimeInterval
    var serverPid: Int32
    var interruptSeq: Int
    var queue: [VoiceUtterance]

    init?(_ d: [String: Any]?) {
        guard let d, d["state"] as? String == "active", let id = d["id"] as? String,
              let appId = d["appId"] as? String, let channel = d["channel"] as? String,
              let token = d["botToken"] as? String, let uid = d["botUid"] as? Int else { return nil }
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        let tts = d["tts"] as? [String: Any]
        self.id = id
        self.appId = appId
        self.channel = channel
        self.token = token
        self.uid = UInt(max(0, uid))
        voice = (tts?["voice"] as? String) ?? "Damayanti"
        rate = Int(num(tts?["rate"]))
        heartbeat = num(d["heartbeatTs"])
        heartbeatTimeout = num(d["heartbeatTimeout"]) > 0 ? num(d["heartbeatTimeout"]) : 60
        expires = num(d["expiresTs"])
        serverPid = Int32(num(d["serverPid"]))
        interruptSeq = Int(num(d["interruptSeq"]))
        queue = ((d["queue"] as? [[String: Any]]) ?? []).compactMap {
            guard let id = $0["id"] as? String, let text = $0["text"] as? String, !text.isEmpty else { return nil }
            return VoiceUtterance(id: id, replyTo: ($0["replyTo"] as? String) ?? "",
                                  kind: ($0["kind"] as? String) ?? "reply", text: text, ts: num($0["ts"]))
        }
    }

    /// Jaring pengaman kalau server tidak sempat menutupnya: HP hilang, lewat batas, atau server mati.
    func isDead(now: Date, serverAlive: (Int32) -> Bool) -> Bool {
        let t = now.timeIntervalSince1970
        return t - heartbeat > heartbeatTimeout + 5 || t > expires || (serverPid > 0 && !serverAlive(serverPid))
    }
}

struct VoiceBotStatus: Equatable {
    var callId = ""
    var state = "idle"          // idle | joining | joined | error
    var detail = ""
    var speaking: VoiceUtterance?
}

/// Semua aturan bot, tanpa SDK. Tidak thread-safe: panggil semuanya dari satu antrean.
final class VoiceBotCore {
    /// (teks, suara, kecepatan, selesai(PCM atau nil)). `selesai` harus dipanggil di antrean yang sama.
    typealias Synth = (String, String, Int, @escaping (Data?) -> Void) -> Void

    private let makeSink: () -> VoiceSink?
    private let synth: Synth
    private let serverAlive: (Int32) -> Bool
    private(set) var status = VoiceBotStatus()
    private var call: VoiceCall?
    private var sink: VoiceSink?
    private var done = Set<String>()                    // ucapan yang sudah (atau tidak akan) diucapkan
    private var interruptSeen = 0
    private var generation = 0                          // naik saat sintesis yang berjalan harus dibuang
    private var synthesizing = false
    private var joinStarted = Date.distantPast
    private var failedAt: Date?
    private var attempts = 0
    private var pcm = Data()
    private var offset = 0
    private var framesSent = 0
    private var speakStart: Date?

    static let joinTimeout: TimeInterval = 15
    static let retryAfter: TimeInterval = 5
    static let maxAttempts = 3
    static let leadFrames = 5                           // 50 ms di depan waktu nyata
    static let messageLimit = 1000                      // batas satu pesan data stream Agora: 1 KB

    var inCall: Bool { call != nil }

    init(makeSink: @escaping () -> VoiceSink?, synth: @escaping Synth, serverAlive: @escaping (Int32) -> Bool) {
        self.makeSink = makeSink
        self.synth = synth
        self.serverAlive = serverAlive
    }

    /// Keadaan sink (dipanggil pemilik di antrean yang sama).
    func sinkState(_ from: VoiceSink, _ state: String, _ detail: String, now: Date = Date()) {
        guard from === sink else { return }
        if state == "joined" {
            status.state = "joined"
            status.detail = ""
            attempts = 0
        } else if state == "error" {
            fail(detail, now: now)
        }
    }

    func update(_ new: VoiceCall?, now: Date) {
        var wanted = new
        if wanted?.isDead(now: now, serverAlive: serverAlive) == true { wanted = nil }
        guard let next = wanted else {
            if call != nil { leave() }
            return
        }
        if next.id != call?.id {
            if call != nil { leave() }
            call = next
            interruptSeen = next.interruptSeq
            // Yang sudah lama diantre (mis. app baru dinyalakan ulang) tidak diucapkan lagi.
            done = Set(next.queue.filter { now.timeIntervalSince1970 - $0.ts > 30 }.map(\.id))
            attempts = 0
            join(now: now)
        } else {
            call = next
            if next.interruptSeq != interruptSeen {
                interruptSeen = next.interruptSeq
                stopSpeaking(interrupted: true)
                done.formUnion(next.queue.map(\.id))
            }
            if status.state == "joining", now.timeIntervalSince(joinStarted) > Self.joinTimeout {
                fail("tidak tersambung ke channel dalam \(Int(Self.joinTimeout)) detik", now: now)
            } else if status.state == "error", let f = failedAt, now.timeIntervalSince(f) > Self.retryAfter,
                      attempts < Self.maxAttempts {
                join(now: now)
            }
        }
        speakNext()
    }

    private func join(now: Date) {
        guard let call else { return }
        attempts += 1
        failedAt = nil
        joinStarted = now
        status = VoiceBotStatus(callId: call.id, state: "joining")
        guard let s = makeSink() else {
            attempts = Self.maxAttempts
            fail("app dibangun tanpa SDK Agora RTC", now: now)
            return
        }
        sink = s
        s.join(appId: call.appId, channel: call.channel, token: call.token, uid: call.uid)
    }

    private func fail(_ detail: String, now: Date) {
        stopSpeaking(interrupted: true)
        sink?.leave()
        sink = nil
        failedAt = now
        status.state = "error"
        status.detail = detail
    }

    private func leave() {
        stopSpeaking(interrupted: true)
        sink?.leave()
        sink = nil
        call = nil
        failedAt = nil
        status = VoiceBotStatus()
    }

    private func speakNext() {
        guard let call, status.state == "joined", status.speaking == nil, !synthesizing else { return }
        var pending = call.queue.filter { !done.contains($0.id) }
        // "Sebentar…" tidak perlu lagi kalau jawabannya sudah ada.
        if pending.contains(where: { $0.kind != "filler" }) {
            done.formUnion(pending.filter { $0.kind == "filler" }.map(\.id))
            pending.removeAll { $0.kind == "filler" }
        }
        guard let u = pending.first else { return }
        done.insert(u.id)
        synthesizing = true
        let g = generation
        synth(u.text, call.voice, call.rate) { [weak self] data in
            guard let self, g == self.generation else { return }
            self.synthesizing = false
            guard let data else {
                self.status.detail = "`say` gagal membuat audio (suara \(call.voice))"
                return
            }
            self.pcm = Data(count: VoiceAudio.leadBytes) + data + Data(count: VoiceAudio.tailBytes)
            self.offset = 0
            self.framesSent = 0
            self.speakStart = nil
            self.status.speaking = u
            self.announce(u, state: "start", interrupted: false)
        }
    }

    /// Dorong frame yang sudah waktunya (panggil tiap ±10 ms selama ada ucapan).
    func pump(now: Date) {
        guard let sink, status.speaking != nil else { return }
        let start = speakStart ?? now
        speakStart = start
        let due = Int(now.timeIntervalSince(start) * 100 + 0.001) + Self.leadFrames
        while framesSent < due && offset < pcm.count {
            var frame = pcm.subdata(in: offset..<min(pcm.count, offset + VoiceAudio.frameBytes))
            if frame.count < VoiceAudio.frameBytes { frame.append(Data(count: VoiceAudio.frameBytes - frame.count)) }
            sink.push(frame)
            offset += VoiceAudio.frameBytes
            framesSent += 1
        }
        // Selesai setelah audionya memang habis diputar, bukan setelah frame terakhir didorong.
        if offset >= pcm.count && now.timeIntervalSince(start) >= Double(framesSent) / 100 {
            stopSpeaking(interrupted: false)
            speakNext()
        }
    }

    private func stopSpeaking(interrupted: Bool) {
        generation += 1
        synthesizing = false
        pcm = Data()
        offset = 0
        guard let u = status.speaking else { return }
        status.speaking = nil
        announce(u, state: "end", interrupted: interrupted)
    }

    private func announce(_ u: VoiceUtterance, state: String, interrupted: Bool) {
        sink?.send(Self.message(u, state: state, interrupted: interrupted))
    }

    /// Pesan `pmSpeaking` untuk data stream, maksimal 1 KB (teks dipotong kalau perlu, ditandai `cut`).
    static func message(_ u: VoiceUtterance, state: String, interrupted: Bool) -> Data {
        var o: [String: Any] = ["t": "pmSpeaking", "state": state, "id": u.id, "kind": u.kind, "replyTo": u.replyTo]
        if state == "end" { o["interrupted"] = interrupted }
        var text = state == "start" ? u.text : nil
        while true {
            if let text { o["text"] = text }
            let data = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
            guard data.count > messageLimit, let t = text, !t.isEmpty else { return data }
            text = String(t.prefix(t.count - max(1, (data.count - messageLimit) / 4)))
            o["cut"] = true
        }
    }
}

// MARK: - Agora RTC

#if canImport(AgoraRtcKit)
final class AgoraVoiceSink: NSObject, VoiceSink, AgoraRtcEngineDelegate {
    var onState: ((String, String) -> Void)?
    private let lock = NSLock()                         // push/send datang dari antrean suara, sisanya di main
    private var engine: AgoraRtcEngineKit?
    private var track: Int = -1
    private var stream: Int = 0

    func join(appId: String, channel: String, token: String, uid: UInt) {
        DispatchQueue.main.async { [self] in
            let config = AgoraRtcEngineConfig()
            config.appId = appId
            config.channelProfile = .liveBroadcasting
            let log = AgoraLogConfig()
            log.level = .none                           // log SDK mati: isinya bisa memuat App ID dan token
            config.logConfig = log
            let e = AgoraRtcEngineKit.sharedEngine(with: config, delegate: self)
            e.setClientRole(.broadcaster)
            e.enableLocalAudio(false)                   // mikrofon Mac tidak pernah dipakai
            let trackConfig = AgoraAudioTrackConfig()
            trackConfig.enableLocalPlayback = false     // tidak diputar di Mac
            let id = Int(e.createCustomAudioTrack(.direct, config: trackConfig))
            lock.withLock { engine = e; track = id }
            let options = AgoraRtcChannelMediaOptions()
            options.channelProfile = .liveBroadcasting
            options.clientRoleType = .broadcaster
            options.publishMicrophoneTrack = false
            options.publishCameraTrack = false
            options.publishCustomAudioTrack = true
            options.publishCustomAudioTrackId = id
            options.autoSubscribeAudio = false
            options.autoSubscribeVideo = false
            let code = e.joinChannel(byToken: token, channelId: channel, uid: uid, mediaOptions: options, joinSuccess: nil)
            if code != 0 { onState?("error", "join ditolak (\(code))") }
        }
    }

    func push(_ frame: Data) {
        lock.withLock {
            guard let engine else { return }
            var copy = [UInt8](frame)
            copy.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = engine.pushExternalAudioFrameRawData(base, samples: VoiceAudio.frameSamples,
                                                         sampleRate: VoiceAudio.sampleRate, channels: 1, trackId: track,
                                                         timestamp: ProcessInfo.processInfo.systemUptime * 1000)
            }
        }
    }

    func send(_ message: Data) {
        lock.withLock {
            guard let engine, stream > 0 else { return }
            let code = engine.sendStreamMessage(stream, data: message)
            if code != 0 { DebugLog.write("voice: pesan data stream gagal (\(code))") }
        }
    }

    func leave() {
        DispatchQueue.main.async { [self] in
            let e: AgoraRtcEngineKit? = lock.withLock {
                let e = engine
                engine = nil
                stream = 0
                return e
            }
            guard let e else { return }
            e.leaveChannel(nil)
            e.destroyCustomAudioTrack(track)
            AgoraRtcEngineKit.destroy()
        }
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didJoinChannel channel: String, withUid uid: UInt, elapsed: Int) {
        var id = 0
        let config = AgoraDataStreamConfig()
        config.ordered = true
        if engine.createDataStream(&id, config: config) == 0 { lock.withLock { stream = id } }
        onState?("joined", "")
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, connectionChangedTo state: AgoraConnectionState,
                   reason: AgoraConnectionChangedReason) {
        if state == .failed { onState?("error", "koneksi gagal (alasan \(reason.rawValue))") }
    }

    func rtcEngine(_ engine: AgoraRtcEngineKit, didOccurError errorCode: AgoraErrorCode) {
        DebugLog.write("voice: error SDK \(errorCode.rawValue)")
    }
}
#endif

enum RtcSDK {
    static var version: String? {
        #if canImport(AgoraRtcKit)
        return AgoraRtcEngineKit.getSdkVersion()
        #else
        return nil
        #endif
    }

    static func sink() -> VoiceSink? {
        #if canImport(AgoraRtcKit)
        return AgoraVoiceSink()
        #else
        return nil
        #endif
    }
}

// MARK: - Layanan di app

/// Mengikuti voice-call.json selama app jalan dan melapor ke voice-bot.json. Semua state di antrean `queue`.
final class VoiceCallService {
    static let shared = VoiceCallService()

    static var callURL: URL { DataFile.url("voice-call.json") }
    static var botURL: URL { DataFile.url("voice-bot.json") }

    private let queue = DispatchQueue(label: "deskwidgets.voice", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var core: VoiceBotCore?
    private var activity: NSObjectProtocol?             // cegah App Nap selama panggilan (audio tersendat)
    private var readAt = Date.distantPast
    private var written: VoiceBotStatus?
    private var fast = false

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            core = VoiceBotCore(
                makeSink: { [weak self] in
                    guard let self, let sink = RtcSDK.sink() else { return nil }
                    sink.onState = { [weak self, weak sink] state, detail in
                        self?.queue.async { if let sink { self?.core?.sinkState(sink, state, detail) } }
                    }
                    return sink
                },
                synth: { [queue] text, voice, rate, done in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = VoiceAudio.synthesize(text, voice: voice, rate: rate)
                        queue.async { done(data) }
                    }
                },
                serverAlive: { kill($0, 0) == 0 || errno != ESRCH })
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            t.setEventHandler { [weak self] in self?.tick() }
            t.schedule(deadline: .now(), repeating: .milliseconds(500))
            timer = t
            t.resume()
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            core?.update(nil, now: Date())
            core = nil
            endActivity()
            try? FileManager.default.removeItem(at: Self.botURL)
        }
    }

    private func tick() {
        guard let core else { return }
        let now = Date()
        if now.timeIntervalSince(readAt) >= 0.3 {
            readAt = now
            // Tanpa SDK tidak ada yang diikuti; voice-bot.json tetap ditulis supaya HP tahu alasannya.
            core.update(RtcSDK.version == nil ? nil : VoiceCall(DataFile.read(Self.callURL)), now: now)
        }
        core.pump(now: now)
        if core.inCall != fast {
            fast = core.inCall
            timer?.schedule(deadline: .now(), repeating: .milliseconds(fast ? 10 : 500), leeway: .milliseconds(fast ? 1 : 100))
            if fast {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                 reason: "Ngobrol dengan PM")
            } else {
                endActivity()
            }
        }
        write(core.status)
    }

    private func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func write(_ s: VoiceBotStatus) {
        if s == written, FileManager.default.fileExists(atPath: Self.botURL.path) { return }
        var speaking: Any = NSNull()
        if let u = s.speaking {
            speaking = ["id": u.id, "kind": u.kind, "text": u.text, "replyTo": u.replyTo, "callId": s.callId]
        }
        let o: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier), "sdk": RtcSDK.version ?? "",
                                "callId": s.callId, "state": s.state, "detail": s.detail, "speaking": speaking]
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: Self.botURL, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.botURL.path)
        written = s
    }
}
