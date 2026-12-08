import CryptoKit
import Foundation

// MARK: - Relay: amplop terenkripsi, anti-ulangan, dan penerusan ke deskctl (tanpa SDK Agora)
//
// Format kawat: docs/mobile-api.md bagian "Relay". File ini sengaja hanya memakai Foundation + CryptoKit: dipakai
// app (RelayService.swift) dan dikompilasi sendiri oleh tests/test_relay.py (tests/relay_driver.swift).
//
// Pesan yang tidak bisa dibuktikan datang dari HP yang tersambung (format salah, perangkat tidak dikenal, gagal
// dekripsi, ulangan) dibuang diam-diam: tidak dibalas, supaya orang lain tidak bisa menghabiskan kuota Agora Mac.

enum RelayWire {
    static let version = 1
    static let chunkBytes = 20_000          // potongan teks asli; setelah base64 + amplop tetap di bawah 32 KB
    static let maxMessageBytes = 32_768
    static let maxRequestParts = 8
    static let maxReplyParts = 16
    static let window: TimeInterval = 120   // selisih jam HP ↔ Mac yang diterima

    struct Frame {
        var device: String
        var msgId: String
        var part: Int
        var total: Int
        var nonce: Data
        var sealed: Data                    // ciphertext + tag 16 byte
    }

    /// "up" = HP → Mac, "down" = Mac → HP. Ikut di AAD supaya pesan tidak bisa dipantulkan balik.
    static func aad(_ direction: String, _ device: String, _ msgId: String, _ part: Int, _ total: Int) -> Data {
        Data("dwr1|\(direction)|\(device)|\(msgId)|\(part)|\(total)".utf8)
    }

    static func isHex(_ s: String, _ range: ClosedRange<Int>) -> Bool {
        range.contains(s.utf8.count) && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    static func seal(_ plain: Data, key: SymmetricKey, direction: String, device: String, msgId: String,
                     part: Int, total: Int, nonce: AES.GCM.Nonce = AES.GCM.Nonce()) -> String? {
        guard let box = try? AES.GCM.seal(plain, using: key, nonce: nonce,
                                          authenticating: aad(direction, device, msgId, part, total)) else { return nil }
        let obj: [String: Any] = ["v": version, "d": device, "i": msgId, "p": part, "n": total,
                                  "iv": Data(nonce).base64EncodedString(),
                                  "c": (box.ciphertext + box.tag).base64EncodedString()]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func parse(_ text: String) -> Frame? {
        guard text.utf8.count <= maxMessageBytes,
              let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              o["v"] as? Int == version,
              let d = o["d"] as? String, isHex(d, 1...32),
              let i = o["i"] as? String, isHex(i, 16...32),
              let p = o["p"] as? Int, let n = o["n"] as? Int, n >= 1, n <= maxReplyParts, p >= 0, p < n,
              let iv = (o["iv"] as? String).flatMap({ Data(base64Encoded: $0) }), iv.count == 12,
              let c = (o["c"] as? String).flatMap({ Data(base64Encoded: $0) }), c.count >= 16 else { return nil }
        return Frame(device: d, msgId: i, part: p, total: n, nonce: iv, sealed: c)
    }

    static func open(_ f: Frame, key: SymmetricKey, direction: String) -> Data? {
        guard let nonce = try? AES.GCM.Nonce(data: f.nonce),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: f.sealed.dropLast(16), tag: f.sealed.suffix(16))
        else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: aad(direction, f.device, f.msgId, f.part, f.total))
    }

    /// Teks asli → pesan-pesan terenkripsi; nil kalau lebih dari `maxReplyParts` potongan.
    static func frames(_ plain: Data, key: SymmetricKey, direction: String, device: String, msgId: String) -> [String]? {
        let total = max(1, (plain.count + chunkBytes - 1) / chunkBytes)
        guard total <= maxReplyParts else { return nil }
        let bytes = Data(plain)             // indeks mulai dari 0
        let out = (0..<total).compactMap { k -> String? in
            let from = k * chunkBytes
            return seal(bytes.subdata(in: from..<min(bytes.count, from + chunkBytes)), key: key, direction: direction,
                        device: device, msgId: msgId, part: k, total: total)
        }
        return out.count == total ? out : nil
    }

    static func newMsgId() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    /// Hanya GET/POST ke /api/mobile/*, kecuali pair, relay (berisi kunci) dan events (SSE).
    static func allowed(method: String, path: String) -> Bool {
        guard method == "GET" || method == "POST", path.utf8.count <= 600 else { return false }
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let route = parts[0], query = parts.count > 1 ? parts[1] : ""
        func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) == s.startIndex..<s.endIndex }
        guard matches(route, "^/api/mobile(/[A-Za-z0-9_.~%:@$-]+)+$"),
              query.isEmpty || matches(query, "^[A-Za-z0-9_.~%=&+:,-]+$"),
              let decoded = route.removingPercentEncoding else { return false }
        let segments = decoded.dropFirst("/api/mobile/".count).split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), let first = segments.first else { return false }
        return !["pair", "relay", "events"].contains(String(first))
    }

    /// Kunci tiap HP dari mobile-devices.json (HP yang dicabut hilang dari file, jadi langsung ditolak).
    static func deviceKeys(_ url: URL) -> [String: SymmetricKey] {
        guard let data = try? Data(contentsOf: url),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = o["devices"] as? [[String: Any]] else { return [:] }
        var out: [String: SymmetricKey] = [:]
        for d in list {
            if let id = d["id"] as? String, let key = (d["relayKey"] as? String).flatMap({ Data(base64Encoded: $0) }), key.count == 32 {
                out[id] = SymmetricKey(data: key)
            }
        }
        return out
    }
}

struct RelayRequest {
    var device: String
    var method: String
    var path: String
    var token: String
    var body: Data?
}

final class RelayEngine {
    typealias Forward = (RelayRequest, @escaping (_ status: Int, _ body: Any) -> Void) -> Void
    typealias Publish = (_ userId: String, _ message: String) -> Void

    private let devices: () -> [String: SymmetricKey]
    private let forward: Forward
    private let publish: Publish
    private let seenURL: URL?
    private let now: () -> Date
    private let lock = NSLock()
    private var seen: [String: Double] = [:]                  // "device|msgId" → kedaluwarsa (detik epoch)
    private var pending: [String: (parts: [Int: Data], total: Int, since: Date)] = [:]
    private var recent: [String: [Date]] = [:]                // batas permintaan per HP
    static let perMinute = 60

    init(devices: @escaping () -> [String: SymmetricKey], forward: @escaping Forward, publish: @escaping Publish,
         seenURL: URL? = nil, now: @escaping () -> Date = Date.init) {
        self.devices = devices
        self.forward = forward
        self.publish = publish
        self.seenURL = seenURL
        self.now = now
        if let seenURL, let data = try? Data(contentsOf: seenURL),
           let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Double] {
            seen = o
        }
    }

    /// Satu pesan dari relay. `done` selalu dipanggil sekali (sesudah balasan, kalau ada, dikirim).
    /// true di `done` = permintaan sah yang diterima.
    func receive(from userId: String, text: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard let f = RelayWire.parse(text), f.total <= RelayWire.maxRequestParts, userId == "phone-\(f.device)",
              let key = devices()[f.device], let piece = RelayWire.open(f, key: key, direction: "up") else { return done(false) }
        let id = "\(f.device)|\(f.msgId)"
        guard let plain = assemble(id, f, piece) else { return done(false) }
        guard let o = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any], o["t"] as? String == "req",
              let ts = (o["ts"] as? NSNumber)?.doubleValue, let method = o["method"] as? String,
              let path = o["path"] as? String, let token = o["token"] as? String else { return done(false) }

        let time = now().timeIntervalSince1970
        lock.lock()
        seen = seen.filter { $0.value > time }
        let replay = seen[id] != nil
        if !replay {
            seen[id] = max(time, ts / 1000) + RelayWire.window + 1
            saveSeen()
        }
        let count = (recent[f.device] ?? []).filter { now().timeIntervalSince($0) < 60 } + [now()]
        recent[f.device] = Array(count.suffix(Self.perMinute + 5))
        lock.unlock()
        if replay { return done(false) }

        func answer(_ status: Int, _ body: Any, accepted: Bool) {
            self.send(["t": "res", "status": status, "body": body], device: f.device, key: key, msgId: f.msgId)
            done(accepted)
        }
        func refuse(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) {
            answer(status, extra.merging(["error": code, "message": message]) { a, _ in a }, accepted: false)
        }
        if count.count > Self.perMinute {
            if count.count > Self.perMinute + 3 { return done(false) }      // diam: jangan boros kuota
            return refuse(429, "rate_limited", "Terlalu banyak permintaan lewat relay. Tunggu sebentar.")
        }
        if abs(time - ts / 1000) > RelayWire.window {
            return refuse(409, "stale", "Jam HP dan Mac berbeda terlalu jauh.", ["serverTime": Int(time * 1000)])
        }
        guard RelayWire.allowed(method: method, path: path) else {
            return refuse(403, "relay_forbidden", "Tidak tersedia lewat relay.")
        }
        var body: Data?
        if let b = o["body"], !(b is NSNull) {
            guard let d = b as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: d)
            else { return refuse(400, "bad_request", "body harus objek JSON.") }
            body = data
        }
        forward(RelayRequest(device: f.device, method: method, path: path, token: token, body: body)) { status, reply in
            answer(status, reply, accepted: true)
        }
    }

    /// Pemberitahuan pendek (aksi baru) ke semua HP. Tidak ada antrean: HP yang tidak tersambung melewatkannya.
    func notify(_ actions: [[String: Any]]) {
        for (device, key) in devices() {
            for a in actions {
                send(["t": "event", "event": "action", "data": a], device: device, key: key, msgId: RelayWire.newMsgId())
            }
        }
    }

    private func send(_ object: [String: Any], device: String, key: SymmetricKey, msgId: String) {
        var o = object
        o["ts"] = Int(now().timeIntervalSince1970 * 1000)
        func encode(_ o: [String: Any]) -> [String]? {
            guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return nil }
            return RelayWire.frames(data, key: key, direction: "down", device: device, msgId: msgId)
        }
        let frames = encode(o) ?? encode(["t": "res", "ts": o["ts"]!, "status": 413,
                                          "body": ["error": "too_large", "message": "Balasan terlalu besar untuk relay."]])
        for m in frames ?? [] { publish("phone-\(device)", m) }
    }

    /// Gabungkan potongan; nil selama belum lengkap.
    private func assemble(_ id: String, _ f: RelayWire.Frame, _ piece: Data) -> Data? {
        if f.total == 1 { return piece }
        lock.lock()
        defer { lock.unlock() }
        pending = pending.filter { now().timeIntervalSince($0.value.since) < 60 }
        if pending[id] == nil, pending.keys.filter({ $0.hasPrefix("\(f.device)|") }).count >= 4 { return nil }
        var entry = pending[id] ?? (parts: [:], total: f.total, since: now())
        guard entry.total == f.total else { return nil }
        entry.parts[f.part] = piece
        guard entry.parts.count == f.total else { pending[id] = entry; return nil }
        pending[id] = nil
        return (0..<f.total).reduce(into: Data()) { $0.append(entry.parts[$1]!) }
    }

    /// Dipanggil di bawah `lock`. Bertahan saat app dimulai ulang, supaya pesan rekaman tidak bisa diputar lagi.
    private func saveSeen() {
        guard let seenURL, let data = try? JSONSerialization.data(withJSONObject: seen) else { return }
        let tmp = seenURL.deletingLastPathComponent().appendingPathComponent(".tmp-relay-seen-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(tmp.path, seenURL.path) != 0 { try? FileManager.default.removeItem(at: tmp) }
    }

    /// Teruskan ke `deskctl serve --mobile` di 127.0.0.1. Header relay membuat server menerapkan batasan yang sama
    /// sekali lagi dan memastikan token milik HP yang kuncinya dipakai.
    static func httpForward(port: @escaping () -> Int?) -> Forward {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        let down: [String: Any] = ["error": "server_down", "message": "deskctl serve --mobile tidak jalan di Mac."]
        return { r, done in
            guard let p = port(), let url = URL(string: "http://127.0.0.1:\(p)\(r.path)") else { return done(503, down) }
            var q = URLRequest(url: url)
            q.httpMethod = r.method
            q.setValue("Bearer \(r.token)", forHTTPHeaderField: "Authorization")
            q.setValue(r.device, forHTTPHeaderField: "X-DeskWidgets-Relay-Device")
            if r.method == "POST" {
                q.setValue("application/json", forHTTPHeaderField: "Content-Type")
                q.httpBody = r.body ?? Data("{}".utf8)
            }
            session.dataTask(with: q) { data, response, _ in
                guard let http = response as? HTTPURLResponse else { return done(503, down) }
                let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
                done(http.statusCode, body ?? ["error": "bad_response", "message": "Jawaban server tidak dikenal."])
            }.resume()
        }
    }
}
