import Foundation
#if canImport(AgoraRtmKit)
import AgoraRtmKit
#endif

// MARK: - Relay di app: koneksi keluar ke Agora Signaling
//
// Hidup selama app jalan. Menyala hanya kalau config.json `relay.appId` terisi (proyek Agora khusus relay, TANPA
// App Certificate), ada HP yang tersambung, dan app dibangun dengan SDK (./fetch-agora-sdk.sh lalu ./build.sh).
// Tidak membuka port apa pun. Status ditulis ke relay-status.json untuk `deskctl mobile status`.

protocol RelayTransport: AnyObject {
    var onMessage: ((_ from: String, _ text: String) -> Void)? { get set }
    var onState: ((_ state: String, _ detail: String) -> Void)? { get set }     // connecting | online | error
    func start()
    func publish(to userId: String, message: String)
    func stop()
}

#if canImport(AgoraRtmKit)
final class AgoraRelayTransport: NSObject, RelayTransport, AgoraRtmClientDelegate {
    var onMessage: ((String, String) -> Void)?
    var onState: ((String, String) -> Void)?
    private let appId: String
    private let userId: String
    private var client: AgoraRtmClientKit?

    init(appId: String, userId: String) {
        self.appId = appId
        self.userId = userId
    }

    func start() {
        let config = AgoraRtmClientConfig(appId: appId, userId: userId)
        let log = AgoraRtmLogConfig()
        log.level = AgoraRtmLogLevel.none       // log SDK mati: isinya bisa memuat App ID
        config.logConfig = log
        config.callbackQueue = .main
        onState?("connecting", "")
        do {
            let c = try AgoraRtmClientKit(config, delegate: self)
            client = c
            // Proyek tanpa App Certificate: token = App ID.
            c.login(appId) { [weak self] _, error in
                if let error { self?.onState?("error", "login ditolak: \(error.reason) (\(error.errorCode.rawValue))") }
                else { self?.onState?("online", "") }
            }
        } catch {
            onState?("error", "SDK gagal dimulai: \(error.localizedDescription)")
        }
    }

    func publish(to userId: String, message: String) {
        let options = AgoraRtmPublishOptions()
        options.channelType = .user
        client?.publish(channelName: userId, message: message, option: options) { _, error in
            if let error { DebugLog.write("relay: kirim gagal (\(error.errorCode.rawValue))") }
        }
    }

    func stop() {
        let c = client
        client = nil
        c?.logout { _, _ in _ = c?.destroy() }
    }

    func rtmKit(_ rtmKit: AgoraRtmClientKit, didReceiveMessageEvent event: AgoraRtmMessageEvent) {
        guard event.channelType == .user,
              let text = event.message.stringData ?? event.message.rawData.map({ String(decoding: $0, as: UTF8.self) }) else { return }
        onMessage?(event.publisher, text)
    }

    func rtmKit(_ rtmKit: AgoraRtmClientKit, didReceiveLinkStateEvent event: AgoraRtmLinkStateEvent) {
        switch event.currentState {
        case .connected: onState?("online", "")
        case .failed: onState?("error", event.reason ?? "koneksi gagal")
        case .disconnected, .suspended, .connecting: onState?("connecting", event.reason ?? "")
        default: break
        }
    }
}
#endif

enum RelaySDK {
    static var version: String? {
        #if canImport(AgoraRtmKit)
        return AgoraRtmClientKit.getVersion()
        #else
        return nil
        #endif
    }

    static func transport(appId: String, userId: String) -> RelayTransport? {
        #if canImport(AgoraRtmKit)
        return AgoraRelayTransport(appId: appId, userId: userId)
        #else
        return nil
        #endif
    }
}

@MainActor
final class RelayService {
    static let shared = RelayService()

    private var timer: Timer?
    private var transport: RelayTransport?
    private var engine: RelayEngine?
    private var key = ""                        // appId|macUserId dari koneksi yang sedang dipakai
    private var state = "off"
    private var detail = ""
    private var failedAt: Date?
    private var knownActions: Set<String>?
    private var lastRequest: Date?
    private var written = ""

    static var statusURL: URL { DataFile.url("relay-status.json") }

    /// App ID relay yang sah dari config.json, "" = relay mati.
    static func appId() -> String {
        let relay = DataFile.read(DataFile.url("config.json"))?["relay"] as? [String: Any]
        let v = ((relay?["appId"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return v.count == 32 && v.allSatisfy(\.isHexDigit) ? v : ""
    }

    /// Satu baris untuk jendela "Sambungkan HP".
    static func statusLine() -> String {
        if appId().isEmpty { return "Relay (di luar Wi-Fi): mati" }
        if RelaySDK.version == nil { return "Relay: app dibangun tanpa SDK Agora" }
        let d = DataFile.read(statusURL)
        switch (d?["state"] as? String) ?? "" {
        case "online": return "Relay: tersambung"
        case "connecting": return "Relay: menyambung…"
        case "noDevices": return "Relay: siap setelah ada HP tersambung"
        case "error": return "Relay: gagal — \((d?["detail"] as? String) ?? "")"
        default: return "Relay: belum aktif"
        }
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        disconnect()
        try? FileManager.default.removeItem(at: Self.statusURL)
    }

    private func disconnect() {
        transport?.stop()
        transport = nil
        engine = nil
        key = ""
        knownActions = nil
    }

    private func tick() {
        let appId = Self.appId()
        let devicesURL = DataFile.url("mobile-devices.json")
        let mac = (DataFile.read(DataFile.url("mobile-relay.json"))?["macId"] as? String).map { "mac-\($0)" } ?? ""
        if appId.isEmpty {
            disconnect()
            set("off", "relay.appId belum diatur")
        } else if RelaySDK.version == nil {
            set("noSDK", "app dibangun tanpa SDK Agora (./fetch-agora-sdk.sh lalu ./build.sh)")
        } else if mac.isEmpty || RelayWire.deviceKeys(devicesURL).isEmpty {
            disconnect()
            set("noDevices", "belum ada HP dengan kunci relay (sambungkan HP di Wi-Fi)")
        } else {
            let wanted = "\(appId)|\(mac)"
            let retry = state == "error" && failedAt.map { Date().timeIntervalSince($0) > 30 } == true
            if wanted != key || retry || transport == nil { connect(appId: appId, mac: mac, devicesURL: devicesURL, key: wanted) }
            if state == "online" { pollActions() }
        }
        writeStatus()
    }

    private func connect(appId: String, mac: String, devicesURL: URL, key wanted: String) {
        disconnect()
        guard let t = RelaySDK.transport(appId: appId, userId: mac) else { return }
        key = wanted
        transport = t
        let e = RelayEngine(
            devices: { RelayWire.deviceKeys(devicesURL) },
            forward: RelayEngine.httpForward(port: { MobilePair.serverInfo()?.port }),
            publish: { [weak t] user, message in DispatchQueue.main.async { t?.publish(to: user, message: message) } },
            seenURL: DataFile.url("relay-seen.json"))
        engine = e
        t.onMessage = { [weak self] from, text in
            e.receive(from: from, text: text) { accepted in
                if accepted { Task { @MainActor in self?.lastRequest = Date() } }
            }
        }
        t.onState = { [weak self, weak t] newState, why in
            Task { @MainActor in
                guard let self, let t, self.transport === t else { return }
                self.failedAt = newState == "error" ? Date() : nil
                self.set(newState, why)
                self.writeStatus()
            }
        }
        set("connecting", "")
        t.start()
    }

    /// Aksi baru (izin PM / agen) dari server lokal → pemberitahuan pendek ke HP. Yang sudah ada saat tersambung
    /// bukan berita.
    private func pollActions() {
        guard let info = DataFile.read(MobilePair.serverURL), let port = MobilePair.serverInfo()?.port,
              let file = info["tokenFile"] as? String, !file.isEmpty,
              let token = (try? String(contentsOfFile: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: "http://127.0.0.1:\(port)/api/relay/actions") else { return }
        var q = URLRequest(url: url, timeoutInterval: 4)
        q.setValue(token, forHTTPHeaderField: "X-DeskWidgets-Token")
        URLSession.shared.dataTask(with: q) { [weak self] data, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = o["items"] as? [[String: Any]] else { return }
            Task { @MainActor in
                guard let self, let engine = self.engine else { return }
                let ids = Set(items.compactMap { $0["id"] as? String })
                if let known = self.knownActions {
                    engine.notify(items.filter { !known.contains(($0["id"] as? String) ?? "") })
                }
                self.knownActions = ids
            }
        }.resume()
    }

    private func set(_ newState: String, _ why: String) {
        state = newState
        detail = why
    }

    private func writeStatus() {
        let last = lastRequest.map { ManualTasks.iso($0) } ?? ""
        let now = "\(state)|\(detail)|\(last)"
        if now == written, FileManager.default.fileExists(atPath: Self.statusURL.path) { return }
        var o: [String: Any] = ["state": state, "detail": detail, "pid": Int(ProcessInfo.processInfo.processIdentifier),
                                "at": ManualTasks.iso(Date()), "sdk": RelaySDK.version ?? ""]
        if !last.isEmpty { o["lastRequestAt"] = last }
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]),
              (try? data.write(to: Self.statusURL, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.statusURL.path)
        written = now
    }
}
