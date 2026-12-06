import AppKit
import CoreImage
import SwiftUI

// MARK: - Sambungkan HP (menu bar › "Sambungkan HP…")
//
// Menampilkan QR + kode 6 digit untuk app "DeskWidgets Mobile" (kontrak: docs/mobile-api.md). Sama dengan
// `deskctl mobile pair`: kode ditulis ke mobile-pairing.json (berlaku 5 menit, sekali pakai) dan diperiksa oleh
// `deskctl serve --mobile` saat HP memanggil POST /api/mobile/pair. App ini tidak membuka port apa pun; alamat
// server dibaca dari mobile-server.json (ditulis `deskctl serve --mobile`), cadangannya IP Tailscale Mac ini.

struct MobilePairing: Equatable {
    var code: String
    var expires: Date
    var host: String
    var port: Int
    var name: String
    var serverRunning: Bool

    var url: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let n = String(name.prefix(40)).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return "deskwidgets://pair?host=\(host)&port=\(port)&code=\(code)&name=\(n)"
    }
}

enum MobilePair {
    static let ttl: TimeInterval = 5 * 60
    static let defaultPort = 47823
    static var pairingURL: URL { DataFile.url("mobile-pairing.json") }
    static var serverURL: URL { DataFile.url("mobile-server.json") }

    /// Alamat `deskctl serve --mobile` yang sedang jalan (nil kalau tidak ada / prosesnya sudah mati).
    static func serverInfo() -> (host: String, port: Int)? {
        guard let d = DataFile.read(serverURL), let port = d["port"] as? Int else { return nil }
        if let pid = d["pid"] as? Int, pid > 0, kill(pid_t(pid), 0) != 0, errno == ESRCH { return nil }
        return ((d["host"] as? String) ?? "", port)
    }

    /// IPv4 Tailscale Mac ini (100.64.0.0/10) dari antarmuka jaringan; "" kalau Tailscale mati.
    static func tailscaleIP() -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return "" }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) { return ip }
        }
        return ""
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
        let host = (info?.host.isEmpty == false ? info!.host : tailscaleIP())
        return MobilePairing(code: code, expires: expires, host: host, port: info?.port ?? defaultPort,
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
        q.host = "100.101.102.103"; q.name = "MacBook Fairuz"
        check(q.url == "deskwidgets://pair?host=100.101.102.103&port=\(q.port)&code=\(q.code)&name=MacBook%20Fairuz", "isi QR sesuai kontrak")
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
                } else if model.remaining == 0 {
                    Text("Kode sudah kedaluwarsa").font(.headline)
                } else {
                    if !p.host.isEmpty, let img = MobilePair.qrImage(p.url) {
                        Image(nsImage: img).interpolation(.none).resizable().frame(width: 220, height: 220)
                            .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        Text("IP Tailscale Mac ini tidak ditemukan.\nNyalakan Tailscale, lalu buat kode baru.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                    Text("\(String(p.code.prefix(3))) \(String(p.code.suffix(3)))")
                        .font(.system(size: 34, weight: .bold, design: .monospaced)).textSelection(.enabled)
                    Text("\(p.name) · \(p.host.isEmpty ? "?" : p.host):\(String(p.port))").font(.caption).foregroundStyle(.secondary)
                    Text("Berlaku \(model.remaining / 60):\(String(format: "%02d", model.remaining % 60)) · sekali pakai")
                        .font(.caption).foregroundStyle(.secondary)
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
