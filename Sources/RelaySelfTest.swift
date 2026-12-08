import CryptoKit
import Foundation

// MARK: - `--selftest relay`: HP palsu ↔ transport loopback ↔ RelayEngine (tanpa Agora, tanpa jaringan)

enum RelaySelfTest {
    final class Loopback: RelayTransport {
        var onMessage: ((String, String) -> Void)?
        var onState: ((String, String) -> Void)?
        var sent: [(to: String, text: String)] = []
        func start() { onState?("online", "") }
        func publish(to userId: String, message: String) { sent.append((userId, message)) }
        func stop() {}
    }

    static func run() -> Int32 {
        var bad = 0
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "ok  " : "GAGAL") \(what)"); if !ok { bad += 1 } }
        let device = "0123456789ab"
        let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let seenURL = DataFile.url("relay-seen.json")
        try? FileManager.default.removeItem(at: seenURL)
        var forwarded: [RelayRequest] = []
        var reply: Any = ["ok": true]
        let t = Loopback()
        var revoked = false
        func engine() -> RelayEngine {
            let e = RelayEngine(devices: { revoked ? [:] : [device: key] },
                                forward: { r, done in forwarded.append(r); done(200, reply) },
                                publish: { t.publish(to: $0, message: $1) }, seenURL: seenURL)
            t.onMessage = { e.receive(from: $0, text: $1) }
            return e
        }
        var e = engine()
        t.start()

        func request(_ path: String, method: String = "GET", ts: Date = Date(), id: String = RelayWire.newMsgId(),
                     body: [String: Any]? = nil, with k: SymmetricKey = key) -> [String] {
            var o: [String: Any] = ["t": "req", "ts": Int(ts.timeIntervalSince1970 * 1000), "method": method, "path": path, "token": "tok"]
            if let body { o["body"] = body }
            return RelayWire.frames(try! JSONSerialization.data(withJSONObject: o), key: k, direction: "up", device: device, msgId: id) ?? []
        }
        func deliver(_ frames: [String], from: String = "phone-0123456789ab") -> [String: Any]? {
            t.sent = []
            frames.forEach { t.onMessage?(from, $0) }
            let parts = t.sent.compactMap { RelayWire.parse($0.text) }.sorted { $0.part < $1.part }
            guard !parts.isEmpty, parts.count == parts[0].total, t.sent.allSatisfy({ $0.to == "phone-\(device)" }) else { return nil }
            let plain = parts.reduce(into: Data()) { $0.append(RelayWire.open($1, key: key, direction: "down") ?? Data()) }
            return (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any]
        }

        let first = request("/api/mobile/home")
        let r = deliver(first)
        check(r?["status"] as? Int == 200 && (r?["body"] as? [String: Any])?["ok"] as? Bool == true, "permintaan dibalas terenkripsi")
        check(forwarded.last?.path == "/api/mobile/home" && forwarded.last?.token == "tok" && forwarded.last?.device == device, "diteruskan dengan token + perangkat")
        let n = forwarded.count
        check(deliver(first) == nil && t.sent.isEmpty && forwarded.count == n, "ulangan dibuang")
        e = engine()
        check(deliver(first) == nil && forwarded.count == n, "ulangan tetap dibuang setelah app dimulai ulang")
        check(deliver(request("/api/mobile/home", with: SymmetricKey(size: .bits256))) == nil && t.sent.isEmpty, "kunci salah: diam")
        check(deliver(request("/api/mobile/home"), from: "phone-ffff") == nil && forwarded.count == n, "pengirim tidak cocok: diam")
        var down = request("/api/mobile/home")
        if let f = RelayWire.parse(down[0]), let plain = RelayWire.open(f, key: key, direction: "up") {
            down = [RelayWire.seal(plain, key: key, direction: "down", device: device, msgId: f.msgId, part: 0, total: 1)!]
        }
        check(deliver(down) == nil && forwarded.count == n, "pesan arah balik tidak diterima")
        let stale = deliver(request("/api/mobile/home", ts: Date().addingTimeInterval(-600)))
        check(stale?["status"] as? Int == 409 && forwarded.count == n, "kedaluwarsa: 409 stale, tidak diteruskan")
        for path in ["/api/state", "/api/mobile/pair", "/api/mobile/relay", "/api/mobile/events", "/api/mobile/../state",
                     "/api/mobile/%2e%2e/state", "/api/mobile/%70air", "/api/mobile/tasks/%2F..%2F..%2Fstate", "/api/mobile//home",
                     "http://evil/api/mobile/home", "/api/mobile/home\r\nX: 1"] {
            check(deliver(request(path))?["status"] as? Int == 403 && forwarded.count == n, "ditolak: \(path.debugDescription)")
        }
        check(deliver(request("/api/mobile/home", method: "DELETE"))?["status"] as? Int == 403, "metode selain GET/POST ditolak")
        check(RelayWire.allowed(method: "GET", path: "/api/mobile/agents/app%20prog/screen?lines=40"), "path biasa dengan query diterima")

        reply = ["text": String(repeating: "x", count: 70_000)]
        let big = deliver(request("/api/mobile/agents/a/screen"))
        check(t.sent.count == 4 && t.sent.allSatisfy { $0.text.utf8.count <= RelayWire.maxMessageBytes }, "balasan 70 KB dipecah jadi 4 pesan ≤ 32 KB")
        check(((big?["body"] as? [String: Any])?["text"] as? String)?.count == 70_000, "potongan tersusun utuh")
        reply = ["text": String(repeating: "x", count: 400_000)]
        check(deliver(request("/api/mobile/home"))?["status"] as? Int == 413, "balasan terlalu besar: 413")
        reply = ["ok": true]
        let long = request("/api/mobile/pm/send", method: "POST", body: ["text": String(repeating: "y", count: 45_000)])
        check(long.count == 3 && deliver(Array(long.reversed()))?["status"] as? Int == 200, "permintaan 3 potongan (urutan acak) digabung")
        check((forwarded.last?.body?.count ?? 0) > 45_000, "badan POST utuh")

        t.sent = []
        e.notify([["id": "perm-1", "kind": "agentPermission", "title": "Izin"]])
        let ev = t.sent.first.flatMap { RelayWire.parse($0.text) }.flatMap { RelayWire.open($0, key: key, direction: "down") }
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        check(ev?["t"] as? String == "event" && (ev?["data"] as? [String: Any])?["id"] as? String == "perm-1", "pemberitahuan aksi baru")
        revoked = true
        check(deliver(request("/api/mobile/home")) == nil && t.sent.isEmpty, "HP yang dicabut: diam")
        revoked = false
        var codes: [Int] = []
        for _ in 0..<80 { codes.append((deliver(request("/api/mobile/home"))?["status"] as? Int) ?? 0) }
        check(codes.contains(429) && codes.last == 0, "batas per menit: 429 lalu diam")

        // Vektor uji untuk app HP (docs/mobile-api.md).
        let vector = RelayWire.seal(Data(#"{"t":"req"}"#.utf8), key: key, direction: "up", device: device,
                                    msgId: "00112233445566778899aabbccddeeff", part: 0, total: 1,
                                    nonce: try! AES.GCM.Nonce(data: Data((0..<12).map { UInt8($0) })))
        print("vektor: \(vector ?? "-")")
        print("SDK Agora: \(RelaySDK.version ?? "tidak disertakan")")
        try? FileManager.default.removeItem(at: seenURL)
        return bad == 0 ? 0 : 1
    }
}
