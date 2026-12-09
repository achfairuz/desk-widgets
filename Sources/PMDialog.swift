import SwiftUI
import AppKit
import UserNotifications

// MARK: - Dialog PM (pertanyaan pilihan / izin) → popup modal
//
// Hanya sesi PM. Tiap popup tahu pane asalnya (PMDialog.origin) dan dijawab ke pane itu, bukan ke terminal.target;
// popup dari beberapa sesi tidak dicampur (satu popup per pane, yang terbaru tampil dulu). Dua sumber:
// 1. Layar sesi PM aktif (PMSessionStore; tanpa sesi tercatat: terminal.target), backend yang bisa membaca (herdr,
//    tmux). Tiap 2,5 dtk status + 40 baris terakhir (hanya baca). Kalau layar
//    PM menampilkan dialog Claude Code — pertanyaan pilihan (AskUserQuestion) atau izin ("Do you want to proceed?") —
//    muncul panel mengambang dengan pertanyaan + opsi sebagai tombol. Panel hilang begitu dialog dijawab (dari mana pun).
// 2. Hook Claude Code (`deskctl hook`, event Notification permission_prompt → AppPaths.support/pm-hook-event.json,
//    satu event per sesi/pane di "events"; idle_prompt & notifikasi lain tidak pernah jadi popup; hanya sesi PM
//    menurut PMRules), dipakai saat backend tidak bisa membaca layar (Terminal.app/iTerm2), untuk sesi PM lain
//    selain yang layarnya dibaca, atau selalu bila config `pm.hookPopups` = "always".
//    Stop / UserPromptSubmit / PostToolUse menghapus event itu (dialog sudah selesai).
//    Claude Code mengirim permission_prompt juga untuk pertanyaan pilihan (AskUserQuestion), jadi event saja tidak
//    cukup: layar pane asal (herdr/tmux) dibaca di latar belakang dan diurai seperti sumber 1. Dialog di layar → popup
//    itu (pertanyaan + opsi asli, dijawab dengan tombol ke pane asal); layar terbaca tanpa dialog → tidak ada popup
//    (sudah dijawab); layar tidak terbaca → popup netral "PM butuh tanggapan" dengan "Buka terminal" saja (tidak
//    pernah Enter buta).
// Menjawab hanya lewat klik pengguna: tombol yang SAMA seperti keyboard (panah + Enter, Esc, teks untuk
// "Type something") dikirim lewat backend terminal. Tidak pernah otomatis. Backend yang tidak bisa mengirim tombol
// (Terminal.app) hanya menampilkan instruksi + tombol "Buka terminal".

struct PMDialog: Equatable {
    enum Kind: Equatable { case question, permission }
    enum Source: Equatable { case screen, hook }
    struct Option: Equatable, Identifiable {
        var id: Int { number }
        let number: Int
        let label: String
        var detail: String
        var isOther: Bool
    }
    let kind: Kind
    let tabs: [String]          // header pertanyaan (multi-pertanyaan) — kosong kalau satu
    let title: String?          // dialog izin: "Bash command", "Edit file", …
    let body: [String]          // dialog izin: perintah / penjelasan
    let question: String
    let options: [Option]
    let cursor: Int             // nomor opsi yang sedang dipilih (❯)
    let multiSelect: Bool
    var source: Source = .screen
    /// Id event hook (sumber hook).
    var hookID: String? = nil
    /// Teks pengganti saat tidak bisa dijawab dari popup.
    var note: String? = nil
    /// Pane sesi PM yang bertanya; jawaban dikirim ke sana. nil = terminal.target.
    var origin: PaneOrigin? = nil
    /// Popup hook yang isinya tidak diketahui (layar pane asal tidak terbaca): tanpa opsi, hanya "Buka terminal".
    var fallback = false

    /// Sumber hook: id event. Sumber layar (juga dialog hook yang layarnya terbaca): isi dialog, supaya pertanyaan
    /// berikutnya di dialog yang sama (multi-pertanyaan) dianggap dialog baru, bukan "jawaban belum masuk".
    var signature: String {
        let content = ([question] + tabs + options.map(\.label)).joined(separator: "|")
        let key = source == .hook ? hookID.map { "hook:" + $0 } ?? content : content
        return (origin.map { $0.pane + "|" } ?? "") + key
    }
    var hasOther: Bool { options.contains(where: \.isOther) }
    /// Judul popup / notifikasi / Dynamic Island.
    var heading: String { fallback ? "PM butuh tanggapan" : kind == .permission ? "PM butuh izin" : "PM butuh jawaban" }
    /// Bisa dijawab dari popup (multi-select tidak: perlu centang beberapa opsi di terminal).
    var answerable: Bool { !multiSelect && !options.isEmpty }
}

enum PMDialogParser {
    static let footerMarkers = ["Esc to cancel", "Enter to confirm", "Enter to select"]

    static func isSeparator(_ t: String) -> Bool {
        guard let c = t.first, t.count >= 8 else { return false }
        return "▔─━═▁".contains(c) && t.allSatisfy { $0 == c }
    }

    static let optionRe = try! NSRegularExpression(pattern: #"^(❯\s*)?(\d{1,2})\.\s+(.+)$"#)

    static func option(_ line: String) -> (cursor: Bool, n: Int, label: String)? {
        let ns = line as NSString
        guard let m = optionRe.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
              let n = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        return (m.range(at: 1).location != NSNotFound, n, ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces))
    }

    static func parse(_ screen: String) -> PMDialog? {
        var lines = screen.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        // Dialog selalu di bawah layar.
        let bottom = max(0, trimmed.count - 6)
        guard let foot = trimmed.indices.reversed().first(where: { i in
            i >= bottom && footerMarkers.contains { trimmed[i].contains($0) }
        }) else { return nil }
        // Bagian bawah bisa berisi opsi tambahan di bawah garis pemisah (mis. "Chat about this"):
        // kalau tidak ada pertanyaan di atasnya, coba lagi dari garis pemisah di atasnya.
        var end = foot
        for _ in 0..<3 {
            if let d = parseRegion(lines, trimmed, footer: end, footerLine: trimmed[foot]) { return d }
            guard let sep = (max(0, end - 45)..<end).reversed().first(where: { isSeparator(trimmed[$0]) }) else { break }
            end = sep
        }
        return nil
    }

    private static func parseRegion(_ lines: [String], _ trimmed: [String], footer: Int, footerLine: String) -> PMDialog? {
        let low = max(0, footer - 45)
        // Opsi terdekat di atas footer; dialog dimulai setelah garis pemisah sebelum opsi pertama.
        guard let lastOpt = (low..<footer).reversed().first(where: { option(trimmed[$0]) != nil }) else { return nil }
        var firstOpt = lastOpt
        var i = lastOpt - 1
        while i >= low, !isSeparator(trimmed[i]) {
            if option(trimmed[i]) != nil { firstOpt = i }
            if trimmed[i].hasPrefix("⏺") { break }
            i -= 1
        }
        // Teks pertanyaan: dari garis pemisah terakhir sebelum opsi pertama.
        let start = ((low..<firstOpt).reversed().first { isSeparator(trimmed[$0]) } ?? (low - 1)) + 1
        var tabs: [String] = []
        var head: [String] = []
        for l in trimmed[start..<firstOpt] where !l.isEmpty {
            if l.contains("☐") || l.contains("☒") || l.contains("✔ Submit") || l.hasPrefix("←") {
                tabs = l.replacingOccurrences(of: "←", with: "").replacingOccurrences(of: "→", with: "")
                    .components(separatedBy: CharacterSet(charactersIn: "☐☒✔"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "Submit" }
                continue
            }
            // Pertanyaan kadang diberi garis kiri "│ " oleh Claude Code.
            head.append(l.hasPrefix("│") ? String(l.dropFirst()).trimmingCharacters(in: .whitespaces) : l)
        }
        // Opsi + deskripsi (berhenti di garis pemisah, mis. bagian "Chat about this").
        var opts: [PMDialog.Option] = []
        var cursor = 1
        var multi = false
        for (k, raw) in lines[firstOpt..<footer].enumerated() {
            let l = trimmed[firstOpt + k]
            if isSeparator(l) { break }
            if footerMarkers.contains(where: { l.contains($0) }) { break }
            if let o = option(l) {
                var label = o.label
                if label.hasPrefix("[ ]") || label.hasPrefix("[✔]") || label.hasPrefix("[x]") || label.hasPrefix("☐") || label.hasPrefix("☒") {
                    multi = true
                    label = String(label.drop { "[]✔x ☐☒".contains($0) })
                }
                if o.cursor { cursor = o.n }
                let other = label.range(of: #"^(Type something|Other|Lainnya|Something else)"#,
                                        options: [.regularExpression, .caseInsensitive]) != nil
                opts.append(.init(number: o.n, label: label, detail: "", isOther: other))
            } else if !l.isEmpty, raw.hasPrefix("  "), var last = opts.popLast() {
                last.detail += (last.detail.isEmpty ? "" : " ") + l
                opts.append(last)
            }
        }
        guard !opts.isEmpty else { return nil }
        let isPerm = head.contains { $0.hasPrefix("Do you want to") || $0.hasPrefix("Would you like to") }
            || footerLine.contains("Tab to amend")
        if isPerm {
            let q = head.last { $0.hasPrefix("Do you want") || $0.hasPrefix("Would you like") } ?? "Lanjutkan?"
            let rest = head.filter { $0 != q }
            return PMDialog(kind: .permission, tabs: [], title: rest.first, body: Array(rest.dropFirst().prefix(6)),
                            question: q, options: opts, cursor: cursor, multiSelect: false)
        }
        guard !head.isEmpty else { return nil }
        return PMDialog(kind: .question, tabs: tabs.count > 1 ? tabs : [], title: tabs.count == 1 ? tabs.first : nil,
                        body: [], question: head.joined(separator: "\n"), options: opts, cursor: cursor, multiSelect: multi)
    }
}

@MainActor
final class PMDialogWatcher: ObservableObject {
    static let shared = PMDialogWatcher()

    enum SendState: Equatable { case idle, sending(String), failed(String) }

    @Published private(set) var dialog: PMDialog?
    @Published private(set) var sendState: SendState = .idle
    /// Popup sesi PM lain yang masih menunggu (ditampilkan setelah yang ini dijawab).
    @Published private(set) var othersWaiting = 0
    weak var prompt: PromptStore?
    var openHerdr: () -> Void = {}

    /// Hanya untuk uji (--debug): layar palsu dari file, target lain (pane dummy), kirim hanya dicatat ke log.
    var fakeScreenPath: String?
    var targetOverride: String?
    var dryRunSend = false

    /// Sesi yang layarnya dibaca: sesi PM aktif (atau terminal.target bila belum ada / follow = fixed).
    var screenRoute: PMRoute {
        if let t = targetOverride {
            var c = AppConfig.shared.value
            c.target = t
            return PMRoute(backend: Backends.current(c), source: .config, pane: nil, paneBackend: nil, tab: nil, note: nil)
        }
        return PMSessionStore.shared.preview()
    }
    var backend: TerminalBackend { screenRoute.backend }
    var target: String { backend.label }
    /// Label kecil di popup: tab/pane asal dialog yang tampil.
    var targetLabel: String {
        if let o = dialog?.origin { return "tab \(o.label)" }
        return target
    }

    private var timer: Timer?
    private var inFlight = false
    private var tick = 0
    private var dismissedSignature: String?
    private var notifiedSignature: String?
    private var sentSignature: String?
    /// Event hook yang sudah dijawab dari popup (layar pane asal terbaca): dihapus begitu layar tidak lagi
    /// menampilkan dialog. Tidak dihapus langsung, supaya pertanyaan berikutnya / jawaban yang gagal masih terlihat.
    private var answeredHooks: Set<String> = []
    private var panel: AuditDetailPanel?

    func start() {
        guard timer == nil else { return }
        PMSessionStore.shared.start()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.poll() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        dialog = nil
        hide()
    }

    func poll() {
        guard !inFlight else { return }
        inFlight = true
        tick += 1
        let route = screenRoute, backend = route.backend, fake = fakeScreenPath, every = tick % 4 == 0
        let screenOrigin: PaneOrigin? = route.isSession ? route.pane.map { PaneOrigin(pane: $0, backend: route.paneBackend ?? .herdr, tab: route.tab) } : nil
        let watched = screenOrigin?.pane ?? (backend.kind == .herdr ? backend.target : nil)
        let canRead = backend.canRead || fake != nil
        let hooks = hookCandidates(canRead: canRead, canSendKeys: backend.canSendKeys, watchedPane: watched)
        let c = AppConfig.shared.value
        DispatchQueue.global(qos: .utility).async {
            var screen: String?
            if let fake {
                screen = try? String(contentsOfFile: fake, encoding: .utf8)
            } else if !backend.canRead {
                screen = nil
            } else if backend.kind == .herdr {
                let status = (try? backend.status().get()) ?? "unknown"
                // Dialog membuat status "blocked"; tetap cek sesekali saat "working" (agent latar belakang).
                if status != "working" || every { screen = try? backend.read(.bottom(40)).get() }
            } else {
                screen = try? backend.read(.bottom(40)).get()
            }
            var d = screen.flatMap(PMDialogParser.parse)
            d?.origin = screenOrigin
            // Event hook: baca layar pane asalnya (pertanyaan vs izin vs sudah dijawab).
            let h = Self.resolveHooks(hooks) { Self.readOrigin($0, c) }
            Task { @MainActor in
                self.inFlight = false
                self.othersWaiting = h.others
                for id in h.gone where self.answeredHooks.contains(id) {
                    self.answeredHooks.remove(id)
                    self.clearHook(id)
                }
                let hookShown = self.dialog?.hookID != nil
                self.update(d ?? h.dialog, screenRead: !canRead || screen != nil || h.dialog != nil || hookShown)
            }
        }
    }

    // MARK: Event hook Claude Code

    nonisolated static var hookEventURL: URL { AppPaths.support.appendingPathComponent("pm-hook-event.json") }
    /// Event hook lebih tua dari ini diabaikan (sesi mungkin sudah ditutup).
    nonisolated static let hookMaxAge: TimeInterval = 30 * 60

    /// Event hook yang masih terbuka, terlama dulu (format baru: "events"; format lama: satu event di level atas).
    nonisolated static func hookEvents(_ obj: [String: Any]?) -> [[String: Any]] {
        guard let obj else { return [] }
        if let evs = obj["events"] as? [[String: Any]] { return evs.filter { $0["id"] is String } }
        return obj["id"] is String ? [obj] : []
    }

    static func readHookEvents() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: hookEventURL) else { return [] }
        return hookEvents((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    }

    /// Popup event hook terbaru (`deskctl hook`), layar pane asal dibaca langsung (menjalankan herdr/tmux: hanya untuk
    /// `--selftest hook`; poll() membacanya di latar belakang). nil kalau tidak ada / tidak dipakai untuk backend ini.
    func hookDialog(canRead: Bool, canSendKeys: Bool, watchedPane: String? = nil) -> PMDialog? {
        let c = AppConfig.shared.value
        let r = Self.resolveHooks(hookCandidates(canRead: canRead, canSendKeys: canSendKeys, watchedPane: watchedPane)) { Self.readOrigin($0, c) }
        othersWaiting = r.others
        return r.dialog
    }

    /// Popup generik per event hook yang masih terbuka (terlama dulu), sebelum layar pane asalnya dibaca.
    /// Mode "auto" dengan backend yang membaca layar: hanya event dari pane LAIN (sesi PM yang layarnya tidak dibaca).
    func hookCandidates(canRead: Bool, canSendKeys: Bool, watchedPane: String?) -> [PMDialog] {
        let mode = (AppConfig.shared.raw()["pm"] as? [String: Any])?["hookPopups"] as? String ?? "auto"
        return Self.hookCandidates(Self.readHookEvents(), mode: mode, canRead: canRead, canSendKeys: canSendKeys, watchedPane: watchedPane)
    }

    static func hookCandidates(_ events: [[String: Any]], mode: String, canRead: Bool, canSendKeys: Bool, watchedPane: String?,
                               now: Date = Date(), rules: PMRules? = nil) -> [PMDialog] {
        if mode == "off" { return [] }
        let rules = rules ?? PMRules.current
        let shown = events.filter(rules.accepts).filter { e in
            if !canRead || mode == "always" { return true }
            guard let pane = e["pane"] as? String, !pane.isEmpty else { return false }
            return pane != watchedPane
        }
        return shown.compactMap { dialog(fromHook: $0, canSendKeys: canSendKeys, now: now) }
    }

    /// Event terbaru yang ditampilkan + jumlah sesi lain yang juga menunggu. `screen`: layar pane asal (nil = tidak
    /// terbaca); tanpa `screen` semua event memakai popup netral (tidak ada layar yang dibaca).
    static func pickHook(_ events: [[String: Any]], mode: String, canRead: Bool, canSendKeys: Bool, watchedPane: String?,
                         now: Date = Date(), rules: PMRules? = nil,
                         screen: (PaneOrigin) -> String? = { _ in nil }) -> (dialog: PMDialog?, others: Int) {
        let r = resolveHooks(hookCandidates(events, mode: mode, canRead: canRead, canSendKeys: canSendKeys, watchedPane: watchedPane,
                                            now: now, rules: rules), read: screen)
        return (r.dialog, r.others)
    }

    /// Popup untuk tiap kandidat setelah layar pane asalnya dibaca (`read`; nil = tidak terbaca; dipanggil di latar
    /// belakang). `gone`: id event yang layarnya terbaca tetapi tidak lagi menampilkan dialog.
    nonisolated static func resolveHooks(_ cands: [PMDialog], read: (PaneOrigin) -> String?) -> (dialog: PMDialog?, others: Int, gone: [String]) {
        var shown: [PMDialog] = []
        var gone: [String] = []
        // Paling banyak 6 event terbaru: tiap event = satu pembacaan pane.
        for g in cands.suffix(6) {
            let screen = g.origin.flatMap(read)
            if let d = resolveHook(g, screen: screen) { shown.append(d) } else if let id = g.hookID { gone.append(id) }
        }
        return (shown.last, max(0, shown.count - 1), gone)
    }

    /// Popup dari event hook `g` + layar pane asalnya: dialog di layar (pertanyaan / izin) → popup itu, dijawab dengan
    /// tombol ke pane asal; layar tanpa dialog → nil (sudah dijawab); layar tidak terbaca (nil) → `g` (netral).
    nonisolated static func resolveHook(_ g: PMDialog, screen: String?) -> PMDialog? {
        guard let screen, g.origin != nil else { return g }
        guard var d = PMDialogParser.parse(screen) else { return nil }
        d.origin = g.origin
        d.hookID = g.hookID
        return d
    }

    /// Layar bawah (40 baris) pane asal popup hook; nil kalau tidak terbaca. Menjalankan herdr/tmux: jangan di main thread.
    nonisolated static func readOrigin(_ o: PaneOrigin, _ c: ConfigValue) -> String? {
        try? PMRouter.backend(o.backend, pane: o.pane, c).read(.bottom(40)).get()
    }

    /// Popup netral dari satu event hook, dipakai selama layar pane asal belum / tidak bisa dibaca. Event permission_prompt
    /// juga dikirim untuk pertanyaan pilihan, jadi popup ini tidak pernah menebak jawaban: tanpa opsi, hanya
    /// "Buka terminal" (tidak ada Enter buta).
    static func dialog(fromHook obj: [String: Any], canSendKeys: Bool, now: Date = Date()) -> PMDialog? {
        guard let id = obj["id"] as? String, let at = CalendarBridge.parseDate(obj["at"]),
              now.timeIntervalSince(at) < hookMaxAge else { return nil }
        let type = obj["type"] as? String ?? ""
        let msg = (obj["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let where_ = (obj["cwd"] as? String).map { ($0 as NSString).lastPathComponent }
        let origin = PaneOrigin(obj)
        // Hanya permintaan izin yang jadi popup. idle_prompt ("Claude is waiting for your input", muncul semenit setelah
        // tiap jawaban) dan notifikasi lain hanya dicatat di hook.log oleh deskctl; event lama di file diabaikan.
        guard isPermission(type: type, message: msg) else { return nil }
        let note = origin != nil
            ? "Layar pane asal tidak terbaca, jadi isi dialognya tidak diketahui. Buka terminal untuk menjawab."
            : "Jawab di jendela terminal PM."
        return PMDialog(kind: .permission, tabs: [], title: where_, body: [], question: msg ?? "PM menunggu tanggapan",
                        options: [], cursor: 1, multiSelect: false, source: .hook, hookID: id,
                        note: note, origin: origin, fallback: true)
    }

    /// Sama dengan core.py `hook_is_permission`: type permission_prompt; event tanpa type: "permission" di pesan.
    nonisolated static func isPermission(type: String, message: String?) -> Bool {
        type.isEmpty ? (message?.lowercased().contains("permission") ?? false) : type == "permission_prompt"
    }

    /// Event hook selesai dijawab dari popup: hapus event itu saja (popup sesi lain tetap ada).
    private func clearHook(_ id: String?) {
        guard let id else { return }
        Self.removeHookEvent(id)
    }

    /// Hapus satu event dari pm-hook-event.json (kunci yang sama dengan deskctl: .deskctl.lock).
    @discardableResult
    nonisolated static func removeHookEvent(_ id: String, url: URL = hookEventURL) -> Bool {
        DeskLock.with {
            guard let data = try? Data(contentsOf: url) else { return false }
            let evs = hookEvents((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
            let keep = evs.filter { $0["id"] as? String != id }
            guard keep.count != evs.count else { return false }
            guard var top = keep.last else { try? FileManager.default.removeItem(at: url); return true }
            top["events"] = keep
            if let out = try? JSONSerialization.data(withJSONObject: top, options: [.prettyPrinted, .sortedKeys]) {
                try? out.write(to: url, options: .atomic)
            }
            return true
        }
    }

    private func update(_ d: PMDialog?, screenRead: Bool) {
        guard screenRead || d != nil else { return }      // pane tidak dibaca kali ini: biarkan
        if let s = sentSignature {
            if d?.signature == s {
                if case .sending = sendState { sendState = .failed("Jawaban belum masuk. Buka terminal PM.") }
            } else {
                sentSignature = nil
                sendState = .idle
            }
        }
        if d != dialog {
            dialog = d
            if d == nil { DebugLog.write("pm dialog closed") }
        }
        guard let d else { hide(); dismissedSignature = nil; return }
        if d.signature == dismissedSignature { hide(); return }
        if notifiedSignature != d.signature {
            notifiedSignature = d.signature
            notify(d)
            DebugLog.write("pm dialog: \(d.kind) q=\(d.question.prefix(60)) opts=\(d.options.map { "\($0.number).\($0.label)" }) cursor=\(d.cursor)")
        }
        show()
    }

    private func notify(_ d: PMDialog) {
        let c = UNMutableNotificationContent()
        c.title = d.heading
        c.body = d.kind == .permission && !d.fallback ? [d.title, d.body.first].compactMap { $0 }.joined(separator: " · ") : d.question
        let req = UNNotificationRequest(identifier: "desk-widgets-pmdialog-\(abs(d.signature.hashValue))", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in DebugLog.write("pm dialog notification err=\(String(describing: err))") }
    }

    // MARK: Panel

    /// Mode uji (layar palsu / pane lain): popup TIDAK pernah tampil di layar; uji lewat render offscreen.
    var testMode: Bool { fakeScreenPath != nil || targetOverride != nil }

    private func show() {
        if testMode { hide(); return }
        let host: NSHostingView<ThemedRoot<PMDialogCard>>
        if let p = panel, let h = p.contentView as? NSHostingView<ThemedRoot<PMDialogCard>> {
            host = h
        } else {
            host = NSHostingView(rootView: ThemedRoot(content: PMDialogCard()))
            let p = AuditDetailPanel(size: host.fittingSize, nonActivating: true)
            p.closesOnResignKey = false
            p.level = .floating
            p.contentView = host
            p.onClose = { [weak self] in self?.dismiss() }
            panel = p
        }
        guard let p = panel else { return }
        p.appearance = NSAppearance(named: ThemeManager.shared.kind == .anime ? .darkAqua : .aqua)
        let size = host.fittingSize
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 60)
        if !p.isVisible || p.frame.size != size {
            p.setFrame(NSRect(origin: p.isVisible ? NSPoint(x: p.frame.minX, y: p.frame.maxY - size.height) : origin, size: size), display: true)
        }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func hide() { panel?.orderOut(nil) }

    /// Tutup popup untuk dialog ini saja (muncul lagi kalau ada dialog lain).
    func dismiss() {
        dismissedSignature = dialog?.signature
        hide()
    }

    /// Hanya untuk render screenshot (`--render-screenshots --pm-dialogs`): isi popup tanpa membaca layar / hook.
    func preview(_ d: PMDialog?) {
        dialog = d
        othersWaiting = 0
        sendState = .idle
    }

    /// Tampilkan lagi popup dialog yang sedang ada, juga bila tadi ditutup (klik di Dynamic Island).
    func reopen() {
        guard dialog != nil else { return }
        dismissedSignature = nil
        show()
    }

    var panelFrame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }

    // MARK: Menjawab (hanya dari klik pengguna)

    enum Step: Equatable { case keys([TermKey]), literal(String), submit(String) }

    private func send(_ steps: [Step], label: String) {
        guard let d = dialog else { return }
        sentSignature = d.signature
        sendState = .sending(label)
        let fallback = backend, dry = dryRunSend, origin = d.origin, c = AppConfig.shared.value
        let pick = PMSessionStore.shared.effectivePick, sessions = PMSessionStore.shared.sessions
        // Tombol (panah/Enter/Esc) hanya ke pane asal: tidak pernah dialihkan ke sesi lain.
        let keysOnly = steps.contains { if case .submit = $0 { return false } else { return true } }
        DispatchQueue.global(qos: .userInitiated).async {
            let route = origin.map { _ in PMSessionStore.resolveLive(c, origin: origin, pick: pick, sessions: sessions, keysOnly: keysOnly) }
            let backend = route?.backend ?? fallback
            DebugLog.write("pm dialog answer '\(label)' -> \(backend.label) (\(route?.source.rawValue ?? "layar")) steps=\(steps) dry=\(dry)")
            if let route, route.originGone, keysOnly {
                let msg = "\(route.note ?? "Pane asal sudah tidak ada") — tombol tidak dikirim ke sesi lain."
                Task { @MainActor in
                    self.sendState = .failed(msg)
                    if d.hookID != nil { self.clearHook(d.hookID) }
                }
                return
            }
            var err: String?
            for s in steps where err == nil {
                switch s {
                case .keys(let k): err = backend.sendKeys(k, dryRun: dry)
                case .literal(let t): err = backend.sendLiteral(t, dryRun: dry)
                case .submit(let t): err = backend.send(t, dryRun: dry)
                }
            }
            Task { @MainActor in
                if let err { self.sendState = .failed("Gagal kirim: \(err)"); return }
                if let note = route?.note { self.announceFallback(note) }
                if d.source == .hook {
                    // Tidak bisa diverifikasi dari layar: anggap terjawab, hapus event.
                    self.clearHook(d.hookID)
                    self.sentSignature = nil
                    self.sendState = .idle
                    self.dialog = nil
                    self.hide()
                    return
                }
                // Dialog hook yang layarnya terbaca: event dihapus begitu layar pane asal tidak lagi menampilkan dialog.
                if let id = d.hookID { self.answeredHooks.insert(id) }
                // Verifikasi: baca ulang pane; kalau dialog yang sama masih ada → gagal.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { self.poll() }
            }
        }
    }

    private func moveKeys(to n: Int, from cursor: Int) -> [TermKey] {
        let delta = n - cursor
        return Array(repeating: delta > 0 ? .down : .up, count: abs(delta))
    }

    func choose(_ o: PMDialog.Option) {
        guard let d = dialog else { return }
        // Satu tombol per panggilan (jeda kecil), sama seperti menekan keyboard satu per satu.
        send([.keys(moveKeys(to: o.number, from: d.cursor) + [.enter])], label: o.label)
    }

    func answerOther(_ text: String) {
        guard let d = dialog, let o = d.options.first(where: \.isOther) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if d.source == .hook {          // sesi menunggu input: kirim sebagai pesan biasa
            send([.submit(t)], label: "Balas: \(t)")
            return
        }
        var steps: [Step] = []
        let move = moveKeys(to: o.number, from: d.cursor)
        if !move.isEmpty { steps.append(.keys(move)) }
        steps.append(.literal(t))
        steps.append(.keys([.enter]))
        send(steps, label: "Lainnya: \(t)")
    }

    /// Esc hanya untuk dialog yang terlihat di layar; popup netral (isi tidak diketahui) tidak mengirim tombol apa pun.
    var canCancel: Bool { dialog?.fallback != true && (dialog?.origin != nil || backend.canSendKeys) }

    /// Pane asal sudah ditutup dan teks dialihkan ke sesi lain: beri tahu (popup sudah tertutup).
    private func announceFallback(_ note: String) {
        DebugLog.write("pm dialog fallback: \(note)")
        prompt?.feedback = PromptStore.Feedback(ok: false, message: note)
        let c = UNMutableNotificationContent()
        c.title = "Jawaban dialihkan"
        c.body = note
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "desk-widgets-pmdialog-fallback-\(UUID().uuidString)",
                                                                     content: c, trigger: nil)) { _ in }
    }
    func cancel() { send([.keys([.esc])], label: "Batal (Esc)") }

    func openTerminal() {
        let c = AppConfig.shared.value
        let b = dialog?.origin.map { PMRouter.backend($0.backend, pane: $0.pane, c) } ?? backend
        DispatchQueue.global(qos: .userInitiated).async {
            let err = b.focus()
            Task { @MainActor in
                DebugLog.write("pm dialog buka terminal err=\(err ?? "-")")
                if b.kind == .herdr { self.openHerdr() }
            }
        }
    }
}

// MARK: - Isi popup

struct PMDialogCard: View {
    @Environment(\.palette) var p
    @ObservedObject var w = PMDialogWatcher.shared
    @State private var other = ""

    static let width: CGFloat = 460

    var body: some View {
        Group {
            if let d = w.dialog {
                if p.isComic { comic(d) } else { classic(d) }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.shadowPad)
    }

    var statusText: (String, Bool)? {
        switch w.sendState {
        case .idle: return nil
        case .sending(let l): return ("Mengirim: \(l)…", false)
        case .failed(let m): return (m, true)
        }
    }

    // MARK: Klasik

    func classic(_ d: PMDialog) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let warn = Color(hex: 0xFF7A8A)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: d.fallback ? "bell.badge.fill" : d.kind == .permission ? "lock.shield.fill" : "questionmark.bubble.fill")
                    .foregroundStyle(p.accent)
                Text(d.fallback ? "PM butuh tanggapan" : d.kind == .permission ? "PM minta izin" : "PM butuh jawaban")
                    .font(Theme.font(15, .heavy)).foregroundStyle(p.ink)
                Text(w.targetLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(p.inkSoft).lineLimit(1)
                    .help(w.dialog?.origin.map { "Sesi PM \($0.label) (\($0.pane)); jawaban dikirim ke pane ini" } ?? w.target)
                Spacer(minLength: 4)
                Button(action: { w.dismiss() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(p.soft))
                }
                .buttonStyle(.plain).help("Sembunyikan popup ini (dialog di terminal tetap menunggu)")
            }
            if !d.tabs.isEmpty {
                HStack(spacing: 4) {
                    ForEach(d.tabs, id: \.self) { t in
                        Text(t).font(Theme.font(10, .bold)).foregroundStyle(p.ink)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(p.soft))
                    }
                }
            }
            if let t = d.title {
                Text(t).font(Theme.font(11, .heavy)).foregroundStyle(p.inkSoft).textCase(.uppercase)
            }
            if !d.body.isEmpty {
                Text(d.body.joined(separator: "\n"))
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(p.ink)
                    .textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.rowFill))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(d.question).font(Theme.font(14, .bold)).foregroundStyle(p.ink)
                .fixedSize(horizontal: false, vertical: true)
            if d.answerable {
                VStack(spacing: 5) {
                    ForEach(d.options.filter { !$0.isOther }) { o in
                        Button(action: { w.choose(o) }) {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text("\(o.number)").font(Theme.font(11, .heavy)).foregroundStyle(.white)
                                        .frame(width: 18, height: 18).background(Circle().fill(p.accent))
                                    Text(o.label).font(Theme.font(12.5, .bold)).foregroundStyle(p.ink)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                if !o.detail.isEmpty {
                                    Text(o.detail).font(Theme.font(10.5)).foregroundStyle(p.inkSoft)
                                        .multilineTextAlignment(.leading).padding(.leading, 24)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(o.number == d.cursor ? p.accent.opacity(p.isAnime ? 0.3 : 0.16) : p.rowFill))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointingHand()
                        .disabled(isSending)
                    }
                    if d.hasOther {
                        HStack(spacing: 6) {
                            TextField(d.source == .hook ? "Balas PM…" : "Jawaban lain…", text: $other)
                                .textFieldStyle(.plain).font(Theme.font(12)).foregroundStyle(p.ink)
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.notesFill))
                                .onSubmit { w.answerOther(other) }
                            Button("Kirim") { w.answerOther(other) }
                                .buttonStyle(PillButtonStyle(fill: p.soft, selected: !other.isEmpty))
                                .disabled(other.trimmingCharacters(in: .whitespaces).isEmpty || isSending)
                        }
                    }
                }
            } else {
                Text(d.note ?? "Pertanyaan pilihan-ganda (centang beberapa) — jawab di terminal PM.")
                    .font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft)
            }
            if let (s, bad) = statusText {
                Text(s).font(Theme.font(10.5, .semibold)).foregroundStyle(bad ? warn : p.inkSoft)
            }
            if w.othersWaiting > 0 {
                Text("+\(w.othersWaiting) sesi PM lain juga menunggu (tampil setelah ini dijawab)")
                    .font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft)
            }
            HStack(spacing: 8) {
                Button(action: { w.openTerminal() }) { Label("Buka terminal", systemImage: "terminal") }
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: d.fallback)).pointingHand()
                    .keyboardShortcut(d.fallback ? .defaultAction : nil)
                if w.canCancel {
                    Button(action: { w.cancel() }) { Text("Batal (Esc)") }
                        .buttonStyle(PillButtonStyle(fill: p.soft)).pointingHand()
                        .disabled(isSending)
                        .help("Kirim Esc ke terminal PM")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .background(ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(p.isAnime ? Color(hex: 0x241B45, alpha: 0.95) : Color.white.opacity(0.98))
        })
        .overlay(shape.strokeBorder(p.accent.opacity(0.8), lineWidth: 2))
        .shadow(color: p.shadow.opacity(2), radius: 16, x: 0, y: 6)
    }

    var isSending: Bool { if case .sending = w.sendState { return true } else { return false } }

    // MARK: Komik

    func comic(_ d: PMDialog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                CaptionBox(text: d.fallback ? "PM butuh tanggapan!" : d.kind == .permission ? "PM minta izin!" : "PM butuh jawaban!",
                           color: Comic.yellow, size: 16)
                Text(w.targetLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(Comic.ink.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 4)
                Button(action: { w.dismiss() }) { Text("✕") }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 13, tilt: 0))
                    .help("Sembunyikan popup ini (dialog di terminal tetap menunggu)")
            }
            if !d.tabs.isEmpty {
                HStack(spacing: 5) {
                    ForEach(d.tabs, id: \.self) { t in
                        Text(t.uppercased()).font(Comic.title(11)).foregroundStyle(Comic.ink)
                            .padding(.horizontal, 5).background(Comic.cyan.opacity(0.5))
                            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.3))
                    }
                }
            }
            if let t = d.title { Text(t.uppercased()).font(Comic.title(13)).foregroundStyle(Comic.red) }
            if !d.body.isEmpty {
                Text(d.body.joined(separator: "\n"))
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Comic.ink)
                    .textSelection(.enabled)
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(d.question).font(Comic.handBold(14)).foregroundStyle(Comic.ink)
                .fixedSize(horizontal: false, vertical: true)
            if d.answerable {
                VStack(spacing: 6) {
                    ForEach(d.options.filter { !$0.isOther }) { o in
                        Button(action: { w.choose(o) }) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("\(o.number). \(o.label)").font(Comic.title(14)).foregroundStyle(Comic.ink)
                                    .multilineTextAlignment(.leading)
                                if !o.detail.isEmpty {
                                    Text(o.detail).font(Comic.hand(11)).foregroundStyle(Comic.ink.opacity(0.75))
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(o.number == d.cursor ? Comic.yellow : Color.white)
                            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                            .background(Rectangle().fill(Comic.ink).offset(x: 3, y: 3))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointingHand()
                        .disabled(isSending)
                    }
                    if d.hasOther {
                        HStack(spacing: 6) {
                            TextField(d.source == .hook ? "Balas PM…" : "Jawaban lain…", text: $other)
                                .textFieldStyle(.plain).font(Comic.hand(13)).foregroundStyle(Comic.ink)
                                .padding(.horizontal, 7).padding(.vertical, 4)
                                .background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                                .onSubmit { w.answerOther(other) }
                            Button("KIRIM!") { w.answerOther(other) }
                                .buttonStyle(StickerButtonStyle(fill: Comic.red, text: .white, size: 13, tilt: -2))
                                .disabled(other.trimmingCharacters(in: .whitespaces).isEmpty || isSending)
                        }
                    }
                }
                .padding(.trailing, 3)
            } else {
                Text((d.note ?? "PILIHAN GANDA — JAWAB DI TERMINAL PM").uppercased()).font(Comic.bold(12)).foregroundStyle(Comic.ink.opacity(0.7))
            }
            if let (s, bad) = statusText {
                Text(s.uppercased()).font(Comic.bold(11)).foregroundStyle(bad ? Comic.red : Comic.ink.opacity(0.7))
            }
            if w.othersWaiting > 0 {
                Text("+\(w.othersWaiting) SESI PM LAIN JUGA MENUNGGU").font(Comic.bold(10.5)).foregroundStyle(Comic.ink.opacity(0.7))
            }
            HStack(spacing: 10) {
                Button("BUKA TERMINAL") { w.openTerminal() }
                    .buttonStyle(StickerButtonStyle(fill: d.fallback ? Comic.yellow : Comic.cyan, size: d.fallback ? 15 : 13, tilt: -1)).pointingHand()
                    .keyboardShortcut(d.fallback ? .defaultAction : nil)
                if w.canCancel {
                    Button("BATAL (ESC)") { w.cancel() }
                        .buttonStyle(StickerButtonStyle(fill: .white, size: 13, tilt: 1)).pointingHand()
                        .disabled(isSending)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(ZStack { Comic.paper; Halftone() })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: 6, y: 6))
    }
}
