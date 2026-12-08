import AppKit
import CoreImage
import CryptoKit
import SwiftUI

// MARK: - Sambungkan HP (menu bar › "Sambungkan HP…")
//
// Menampilkan QR + kode 6 digit untuk app "DeskWidgets Mobile" (kontrak: docs/mobile-api.md). Sama dengan
// `deskctl mobile pair`: kode ditulis ke mobile-pairing.json (berlaku 5 menit, sekali pakai) dan diperiksa oleh
// `deskctl serve --mobile` saat HP memanggil POST /api/mobile/pair. App ini tidak membuka port apa pun; alamat dan
// sidik jari sertifikat dibaca dari mobile-server.json (ditulis `deskctl serve --mobile`), cadangannya IP Wi-Fi /
// Tailscale Mac ini dan mobile-tls.crt (dibuat server saat pertama kali jalan).

struct MobilePairing: Equatable {
    var code: String
    var expires: Date
    var lan: [String]
    var tailscale: String
    var fingerprint: String      // SHA-256 sertifikat HTTPS, 64 hex; "" = belum ada
    var port: Int
    var name: String
    var serverRunning: Bool

    var hosts: [String] { lan + (tailscale.isEmpty ? [] : [tailscale]) }

    /// Sama dengan mobile.pair_url di Python. "" kalau belum ada alamat atau sertifikat.
    var url: String {
        guard let first = hosts.first, !fingerprint.isEmpty else { return "" }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let n = String(name.prefix(40)).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var u = "deskwidgets://pair?host=\(first)&port=\(port)&code=\(code)&name=\(n)"
        if !lan.isEmpty { u += "&lan=\(lan.joined(separator: ","))" }
        if !tailscale.isEmpty { u += "&ts=\(tailscale)" }
        return u + "&fp=\(fingerprint)"
    }

    /// 16 digit pertama sidik jari, untuk dicocokkan di HP kalau tidak memindai QR.
    var shortFingerprint: String {
        let f = Array(fingerprint.prefix(16).uppercased())
        return stride(from: 0, to: f.count, by: 4).map { String(f[$0..<min($0 + 4, f.count)]) }.joined(separator: " ")
    }
}

enum MobilePair {
    static let ttl: TimeInterval = 5 * 60
    static let defaultPort = 47823
    static var pairingURL: URL { DataFile.url("mobile-pairing.json") }
    static var serverURL: URL { DataFile.url("mobile-server.json") }
    static var certURL: URL { DataFile.url("mobile-tls.crt") }

    struct ServerInfo { var port: Int; var lan: [String]; var tailscale: String; var fingerprint: String }

    /// `deskctl serve --mobile` yang sedang jalan (nil kalau tidak ada / prosesnya sudah mati).
    static func serverInfo() -> ServerInfo? {
        guard let d = DataFile.read(serverURL), let port = d["port"] as? Int else { return nil }
        if let pid = d["pid"] as? Int, pid > 0, kill(pid_t(pid), 0) != 0, errno == ESRCH { return nil }
        return ServerInfo(port: port, lan: (d["lan"] as? [String]) ?? [], tailscale: (d["tailscale"] as? String) ?? "",
                          fingerprint: (d["fp"] as? String) ?? "")
    }

    /// IPv4 Mac ini per antarmuka.
    private static func interfaces() -> [(name: String, ip: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [(String, String)] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            out.append((String(cString: p.pointee.ifa_name), String(cString: host)))
        }
        return out
    }

    static func isPrivate(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }

    /// Alamat Wi-Fi / Ethernet (en*) di jaringan rumah/kantor, paling banyak dua.
    static func lanIPs() -> [String] {
        Array(interfaces().filter { $0.name.hasPrefix("en") && isPrivate($0.ip) }.map(\.ip).prefix(2))
    }

    /// IPv4 Tailscale Mac ini (100.64.0.0/10); "" kalau Tailscale mati.
    static func tailscaleIP() -> String {
        interfaces().first { i in
            let p = i.ip.split(separator: ".").compactMap { Int($0) }
            return i.name.hasPrefix("utun") && p.count == 4 && p[0] == 100 && (64...127).contains(p[1])
        }?.ip ?? ""
    }

    /// SHA-256 (hex) dari isi DER sertifikat PEM; "" kalau file tidak ada.
    static func fingerprint(of url: URL) -> String {
        guard let pem = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        let body = pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: body), !der.isEmpty else { return "" }
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// Kode baru (menggantikan yang lama). File ditulis dengan izin 600; `fails` / `lockedUntil` dipertahankan.
    static func start(now: Date = Date()) -> MobilePairing? {
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        let expires = now.addingTimeInterval(ttl)
        var obj = DataFile.read(pairingURL) ?? [:]
        obj["code"] = code
        obj["createdAt"] = ManualTasks.iso(now)
        obj["expiresAt"] = ManualTasks.iso(expires)
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return nil }
        let tmp = pairingURL.deletingLastPathComponent().appendingPathComponent(".tmp-pairing-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        guard rename(tmp.path, pairingURL.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return nil
        }
        let info = serverInfo()
        return MobilePairing(code: code, expires: expires, lan: info?.lan ?? lanIPs(),
                             tailscale: info?.tailscale ?? tailscaleIP(),
                             fingerprint: info.map(\.fingerprint) ?? fingerprint(of: certURL),
                             port: info?.port ?? defaultPort,
                             name: Host.current().localizedName ?? "Mac", serverRunning: info != nil)
    }

    /// Kode masih menunggu dipakai? (server menghapusnya setelah HP tersambung)
    static func isPending(_ code: String) -> Bool {
        (DataFile.read(pairingURL)?["code"] as? String) == code
    }

    static func qrImage(_ text: String, side: CGFloat = 220) -> NSImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = f.outputImage, out.extent.width > 0 else { return nil }
        let scale = max(1, floor(side / out.extent.width))
        let big = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(big, from: big.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: big.extent.width, height: big.extent.height))
    }

    /// `--selftest mobilepair`: kode 6 digit, file 600, isi QR sesuai kontrak dan bisa dibaca kembali.
    static func selfTest() -> Int32 {
        var bad = 0
        func check(_ ok: Bool, _ what: String) { print("\(ok ? "ok  " : "GAGAL") \(what)"); if !ok { bad += 1 } }
        guard let p = start() else { print("GAGAL tidak bisa menulis mobile-pairing.json"); return 1 }
        check(p.code.count == 6 && p.code.allSatisfy(\.isNumber), "kode 6 digit")
        check(isPending(p.code), "kode tersimpan di mobile-pairing.json")
        let perm = (try? FileManager.default.attributesOfItem(atPath: pairingURL.path))?[.posixPermissions] as? Int
        check(perm == 0o600, "izin file 600")
        var q = p
        q.lan = ["192.168.1.20"]; q.tailscale = "100.101.102.103"; q.name = "MacBook Fairuz"
        q.fingerprint = String(repeating: "ab", count: 32)
        check(q.url == "deskwidgets://pair?host=192.168.1.20&port=\(q.port)&code=\(q.code)&name=MacBook%20Fairuz"
              + "&lan=192.168.1.20&ts=100.101.102.103&fp=\(q.fingerprint)", "isi QR sesuai kontrak")
        check(q.shortFingerprint == "ABAB ABAB ABAB ABAB", "sidik jari pendek")
        try? "-----BEGIN CERTIFICATE-----\nYWJj\n-----END CERTIFICATE-----\n".write(to: certURL, atomically: true, encoding: .utf8)
        check(fingerprint(of: certURL) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "sidik jari dari file PEM")
        try? FileManager.default.removeItem(at: certURL)
        var decoded: String?
        if let img = qrImage(q.url), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
            decoded = det?.features(in: CIImage(cgImage: cg)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
        }
        check(decoded == q.url, "QR terbaca kembali")
        return bad == 0 ? 0 : 1
    }
}

@MainActor
final class MobilePairModel: ObservableObject {
    @Published var pairing: MobilePairing?
    @Published var remaining = 0
    @Published var paired = false
    @Published var relay = ""
    private var timer: Timer?

    func renew() {
        pairing = MobilePair.start()
        paired = false
        tick()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        relay = RelayService.statusLine()
        guard let p = pairing else { return }
        remaining = max(0, Int(p.expires.timeIntervalSinceNow.rounded()))
        if remaining > 0, !MobilePair.isPending(p.code) { paired = true; stop() }
        if remaining == 0 { stop() }
    }
}

struct MobilePairView: View {
    @ObservedObject var model: MobilePairModel

    var body: some View {
        VStack(spacing: 12) {
            if let p = model.pairing {
                if model.paired {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green)
                    Text("HP tersambung").font(.title3.bold())
                    Text(model.relay).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                } else if model.remaining == 0 {
                    Text("Kode sudah kedaluwarsa").font(.headline)
                } else {
                    if !p.url.isEmpty, let img = MobilePair.qrImage(p.url) {
                        Image(nsImage: img).interpolation(.none).resizable().frame(width: 220, height: 220)
                            .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text(p.hosts.isEmpty ? "Mac ini belum tersambung ke Wi-Fi / LAN.\nSambungkan, lalu buat kode baru."
                             : "Sertifikat belum ada. Jalankan sekali:\ndeskctl serve --mobile\nlalu buat kode baru.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Text("\(String(p.code.prefix(3))) \(String(p.code.suffix(3)))")
                        .font(.system(size: 34, weight: .bold, design: .monospaced)).textSelection(.enabled)
                    Text("\(p.name) · \(p.hosts.first ?? "?"):\(String(p.port))").font(.caption).foregroundStyle(.secondary)
                    if !p.fingerprint.isEmpty {
                        Text("Sidik jari: \(p.shortFingerprint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text("Berlaku \(model.remaining / 60):\(String(format: "%02d", model.remaining % 60)) · sekali pakai")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(model.relay).font(.caption).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    if !p.serverRunning {
                        Text("Server mobile belum jalan. Jalankan di terminal:\ndeskctl serve --mobile")
                            .font(.caption).multilineTextAlignment(.center).foregroundStyle(.orange).textSelection(.enabled)
                    }
                }
            } else {
                Text("Tidak bisa membuat kode (folder data tidak bisa ditulis).").foregroundStyle(.secondary)
            }
            Button("Kode baru") { model.renew() }
        }
        .padding(20)
        .frame(width: 300)
    }
}

@MainActor
enum MobilePairWindow {
    private static var window: NSWindow?
    private static let model = MobilePairModel()
    private static var closeObserver: NSObjectProtocol?

    static func show() {
        model.renew()
        if window == nil {
            let host = NSHostingController(rootView: MobilePairView(model: model))
            let w = NSWindow(contentViewController: host)
            w.title = "Sambungkan HP"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.center()
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { model.stop() }
            }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
