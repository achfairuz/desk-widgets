import SwiftUI
import AppKit

/// Satu prompt yang pernah dikirim (disimpan di AppPaths.support/prompt-history.json, maks. 5).
struct PromptHistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var item: String?        // nil = Umum
    var text: String         // teks pengguna, tanpa awalan [Widget Audit …]
    var status: String       // terkirim | gagal | dry-run
    var error: String?
    // Balasan PM (dibaca dari pane PM setelah terkirim; lihat PromptReply.swift)
    var reply: String?
    var replyAt: Date?
    var replyState: String?  // menunggu | diterima | timeout | terlewat
    var replyComplete: Bool?
    /// Path gambar lampiran (AppPaths.support/prompt-images/*.png).
    var images: [String]?
    /// Balasan lanjutan dari popup "Balasan PM": id prompt awal percakapan.
    var parent: UUID?
    /// Sesi PM (pane herdr/tmux) tujuan prompt ini; balasan dalam percakapan yang sama dikirim ke pane ini juga.
    /// nil = terminal.target dari config.
    var pane: String?
    var paneBackend: String?
    var tab: String?

    var origin: PaneOrigin? { PaneOrigin(pane: pane, backend: paneBackend, tab: tab) }
}

/// Mengirim instruksi ke sesi PM (Claude Code) lewat backend terminal di config.json (herdr / tmux / Terminal.app),
/// dan membaca status sesi itu tiap 5 dtk selama widget terlihat (kalau backend bisa membaca layar).
/// - config.json `terminal.backend` + `terminal.target`; UserDefaults `prompt.dryRun` (atau `--debug-prompt-dry-run`).
@MainActor
final class PromptStore: ObservableObject {
    static let historyURL = AppPaths.support.appendingPathComponent("prompt-history.json")
    nonisolated static let dryRunLogURL = AppPaths.support.appendingPathComponent("prompt-dryrun.log")
    /// Chip aksi cepat dari config.json `prompt.templates` (label + teks).
    static var templates: [PromptTemplate] { AppConfig.shared.value.templates }

    struct Feedback: Equatable { var ok: Bool; var message: String }

    @Published var text = ""
    @Published var selectedItem: String? {
        didSet {
            UserDefaults.standard.set(selectedItem, forKey: "prompt.item")
            if selectedItem != oldValue { PMSessionStore.shared.itemPick = nil }
        }
    }
    @Published private(set) var sending = false
    @Published var feedback: Feedback?
    @Published private(set) var history: [PromptHistoryEntry] = []
    @Published private(set) var pmStatus: String?      // working | idle | blocked | done | unknown
    @Published private(set) var pmError: String?
    /// Riwayat yang balasannya sedang dibuka (disorot).
    @Published var highlightReply: UUID?
    lazy var replies = PromptReplyWatcher(store: self)
    static let historyLimit = 12

    /// Hanya untuk uji (--debug): menimpa mode dry-run.
    var dryRunOverride: Bool?
    weak var window: NSWindow?
    weak var textView: NSTextView?
    private var poller: Timer?
    private var statusInFlight = false

    var target: String { route.pane ?? AppConfig.shared.value.target }
    /// Ke mana prompt di editor dikirim (pemilik tugas terpilih, selain itu sesi dipilih / aktif / terminal.target),
    /// tanpa memanggil herdr.
    var route: PMRoute { PMSessionStore.shared.preview(item: selectedItem) }
    var backend: TerminalBackend { route.backend }

    var dryRun: Bool {
        dryRunOverride ?? (UserDefaults.standard.bool(forKey: "prompt.dryRun")
                           || ProcessInfo.processInfo.arguments.contains("--debug-prompt-dry-run"))
    }

    var canSend: Bool { !sending && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) }

    // MARK: Lampiran gambar

    /// Gambar yang akan ikut terkirim (salinan PNG di prompt-images/), maks. 4.
    @Published var attachments: [URL] = []
    static let maxImages = 4
    static let imagesDir: URL = {
        let d = AppPaths.support.appendingPathComponent("prompt-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let imageTypes: [String] = ["png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "webp", "bmp"]

    /// Simpan gambar sebagai PNG baru; false kalau penuh atau gagal.
    @discardableResult
    func addImage(_ img: NSImage) -> Bool {
        guard attachments.count < Self.maxImages else {
            feedback = Feedback(ok: false, message: "Maksimal \(Self.maxImages) gambar"); return false
        }
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            feedback = Feedback(ok: false, message: "Gambar tidak bisa dibaca"); return false
        }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var url = Self.imagesDir.appendingPathComponent(f.string(from: Date()) + ".png")
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = Self.imagesDir.appendingPathComponent(f.string(from: Date()) + "-\(n).png"); n += 1
        }
        do { try png.write(to: url, options: .atomic) } catch {
            feedback = Feedback(ok: false, message: "Gagal menyimpan gambar"); return false
        }
        attachments.append(url)
        feedback = nil
        DebugLog.write("prompt attach \(url.lastPathComponent) (\(png.count) B)")
        return true
    }

    func addImageFiles(_ urls: [URL]) {
        for u in urls where Self.imageTypes.contains(u.pathExtension.lowercased()) {
            guard let img = NSImage(contentsOf: u) else { continue }
            if !addImage(img) { break }
        }
    }

    func removeAttachment(_ u: URL) {
        attachments.removeAll { $0 == u }
        // Belum terkirim → salinan tidak dipakai lagi.
        if !history.contains(where: { $0.images?.contains(u.path) == true }) { try? FileManager.default.removeItem(at: u) }
    }

    /// Tempel / drop: file gambar atau data gambar (mis. screenshot). false = bukan gambar (biarkan teks biasa).
    func takeImages(from pb: NSPasteboard) -> Bool {
        let files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { Self.imageTypes.contains($0.pathExtension.lowercased()) }
        if !files.isEmpty { addImageFiles(files); return true }
        // Gambar (screenshot = public.png/tiff; gambar dari browser kadang membawa URL sebagai teks) → lampiran.
        // Teks kaya (rtf/html) dianggap teks walau membawa gambar.
        let hasImage = pb.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"),
                                               NSPasteboard.PasteboardType("public.heic")]) != nil
        let richText = pb.availableType(from: [.rtf, .rtfd, .html]) != nil
        let plain = pb.string(forType: .string) ?? ""
        let textIsURL = plain.isEmpty || plain.range(of: #"^\s*(https?|file)://\S+\s*$"#, options: .regularExpression) != nil
        if hasImage && !richText && textIsURL,
           let imgs = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], !imgs.isEmpty {
            for i in imgs { if !addImage(i) { break } }
            return true
        }
        return false
    }

    func chooseImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .image]
        panel.message = "Pilih gambar untuk dikirim ke PM (maks. \(Self.maxImages))"
        NSApp.activate()
        if panel.runModal() == .OK { addImageFiles(panel.urls) }
    }

    /// Hapus salinan gambar yang lebih tua dari 7 hari.
    static func cleanupOldImages() {
        let fm = FileManager.default
        let limit = Date().addingTimeInterval(-7 * 86400)
        for u in (try? fm.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d < limit {
                try? fm.removeItem(at: u)
            }
        }
    }

    /// `snapshotOf`: salinan diam (tanpa timer) untuk render uji offscreen.
    init(snapshotOf src: PromptStore? = nil) {
        selectedItem = UserDefaults.standard.string(forKey: "prompt.item")
        loadHistory()
        if let src {
            text = src.text; selectedItem = src.selectedItem; feedback = src.feedback; attachments = src.attachments
            pmStatus = src.pmStatus; pmError = src.pmError; dryRunOverride = src.dryRun
            return
        }
        poller = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        PromptReplyPopup.store = self
        PMSessionStore.shared.start()
        Self.cleanupOldImages()
        // Pemantauan tidak dilanjutkan setelah app dibuka ulang.
        for i in history.indices where history[i].replyState == "menunggu" { history[i].replyState = "terlewat" }
        PromptDebug.start(self)
    }

    /// Awalan pesan dari config.json `prompt.prefix` ("{item}" = id tugas; tanpa tugas bagian " #{item}" dibuang).
    static func prefix(item: String?, template: String = AppConfig.shared.value.promptPrefix) -> String {
        let t = template.trimmingCharacters(in: .whitespaces)
        if let item {
            return t.contains("{item}") ? t.replacingOccurrences(of: "{item}", with: item) : (t.isEmpty ? "#\(item)" : "\(t) #\(item)")
        }
        return t.replacingOccurrences(of: " #{item}", with: "").replacingOccurrences(of: "#{item}", with: "")
            .replacingOccurrences(of: "{item}", with: "").trimmingCharacters(in: .whitespaces)
    }

    static func message(item: String?, text: String, images: [String] = []) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = prefix(item: item)
        var lines = [head.isEmpty ? body : (body.isEmpty ? head : "\(head) \(body)")]
        lines += images.map { "[gambar] \($0)" }
        return lines.joined(separator: "\n")
    }

    // MARK: Kirim

    /// Pesan yang sedang menunggu dikirim (kotak input terminal PM sedang diketik / format tak dikenali).
    struct Pending: Equatable {
        enum Phase: Equatable { case checking, waiting(String), confirm(String) }
        var item: String?
        var body: String
        var message: String
        var phase: Phase
        var images: [String] = []
        var since = Date()
        var parent: UUID? = nil
        /// Dari editor widget (teks/lampiran editor dikosongkan setelah terkirim) atau dari kotak balas popup.
        var fromEditor = true
        /// Pane yang ditanggapi (kabar PM / percakapan); nil = prompt baru → sesi aktif / dipilih.
        var origin: PaneOrigin? = nil
    }
    @Published private(set) var pending: Pending?
    @Published var forceArmed = false
    @Published private(set) var now = Date()
    static let waitLimit: TimeInterval = 600
    private var recheck: Timer?
    private var checkInFlight = false
    /// Hanya untuk uji (--debug): hasil palsu pemeriksaan kotak input (empty | typing | unknown).
    var fakeInput: InputState?

    func send() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = attachments.map(\.path)
        guard !sending, !body.isEmpty || !images.isEmpty else { return }
        startSend(Pending(item: selectedItem, body: body, message: Self.message(item: selectedItem, text: body, images: images),
                          phase: .checking, images: images))
    }

    /// Balas dari popup "Balasan PM" / kabar PM: jalur kirim yang sama (cek kotak input terminal PM dulu),
    /// awalan [Widget Audit #id] mengikuti prompt asal, dicatat sebagai lanjutan percakapan `thread`.
    /// Tujuan: pemilik tugas `item`, selain itu `origin` (pane pengirim kabar), selain itu pane prompt awal
    /// percakapan, selain itu sesi aktif.
    func sendReply(_ text: String, item: String?, thread: UUID?, origin: PaneOrigin? = nil) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !body.isEmpty else { return }
        let o = replyOrigin(thread: thread, origin: origin)
        startSend(Pending(item: item, body: body, message: Self.message(item: item, text: body), phase: .checking,
                          parent: thread, fromEditor: false, origin: o))
    }

    func replyOrigin(thread: UUID?, origin: PaneOrigin?) -> PaneOrigin? {
        origin ?? thread.flatMap { t in history.first { $0.id == t }?.origin }
    }

    /// "→ tab" untuk kotak balas di popup (balasan tentang `item` di percakapan `thread`).
    func replyLabel(item: String?, thread: UUID?, origin: PaneOrigin? = nil) -> String {
        PMSessionStore.shared.preview(origin: replyOrigin(thread: thread, origin: origin), item: item, editor: false).shortLabel
    }

    /// Bahan rute untuk pesan yang menunggu; rute sungguhan (cek pane) dihitung di latar belakang.
    private struct RouteInputs: @unchecked Sendable {
        let c: ConfigValue, owner: PaneOrigin?, pick: String?, sessions: [PMSession], repo: RepoRef?, rules: PMRules
        func resolve(_ origin: PaneOrigin?) -> PMRoute {
            PMSessionStore.resolveLive(c, origin: origin, pick: pick, sessions: sessions, owner: owner, repo: repo, rules: rules)
        }
    }

    private func routeInputs(_ p: Pending) -> RouteInputs {
        let t = PMSessionStore.shared.target(item: p.item, editor: p.fromEditor)
        return RouteInputs(c: AppConfig.shared.value, owner: t.owner, pick: t.pick, sessions: PMSessionStore.shared.sessions,
                           repo: t.repo, rules: PMRules.current)
    }

    private func startSend(_ p: Pending) {
        sending = true
        feedback = nil
        forceArmed = false
        pending = p
        checkAndSend()
    }

    /// Entri satu percakapan (prompt awal + balasan lanjutan), urut waktu.
    func thread(of id: UUID) -> [PromptHistoryEntry] {
        let root = history.first { $0.id == id }?.parent ?? id
        return history.filter { $0.id == root || $0.parent == root }.sorted { $0.date < $1.date }
    }

    /// Baca kotak input Claude Code di pane target; kirim hanya kalau kosong.
    private func checkAndSend() {
        guard let pend = pending, !checkInFlight else { return }
        checkInFlight = true
        let inputs = routeInputs(pend), fake = fakeInput
        DispatchQueue.global(qos: .userInitiated).async {
            let route = inputs.resolve(pend.origin)
            let state = fake ?? Self.readInputState(backend: route.backend)
            Task { @MainActor in
                self.checkInFlight = false
                guard var cur = self.pending, cur.message == pend.message else { return }   // dibatalkan
                DebugLog.write("prompt input check: \(state) -> \(route.backend.label) (\(route.source.rawValue))")
                switch state {
                case .empty:
                    self.deliver(cur, route: route)
                case .typing(let t):
                    if case .waiting = cur.phase {} else { cur.since = Date() }
                    if Date().timeIntervalSince(cur.since) > Self.waitLimit {
                        self.stopRecheck()
                        self.pending = nil
                        self.finishSend(item: cur.item, body: cur.body, images: cur.images, parent: cur.parent, fromEditor: cur.fromEditor,
                                        error: "Terminal PM masih diketik setelah 10 menit — tidak dikirim", dry: false)
                        return
                    }
                    cur.phase = .waiting(t)
                    self.pending = cur
                    self.startRecheck()
                case .unknown(let why):
                    self.stopRecheck()
                    cur.phase = .confirm(why)
                    self.pending = cur
                }
            }
        }
    }

    private func startRecheck() {
        guard recheck == nil else { return }
        recheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.now = Date()
                self.checkAndSend()
            }
        }
    }

    private func stopRecheck() { recheck?.invalidate(); recheck = nil }

    /// Batalkan pesan yang menunggu; teks tetap di editor.
    func cancelPending() {
        guard pending != nil else { return }
        stopRecheck()
        pending = nil
        sending = false
        forceArmed = false
        feedback = Feedback(ok: true, message: "Dibatalkan, teks tidak dikirim")
    }

    /// "Kirim sekarang" / "Kirim tetap": klik pertama hanya mempersenjatai (peringatan), klik kedua mengirim.
    func forceSend() {
        guard let cur = pending, cur.phase != .checking else { return }
        if !forceArmed {
            forceArmed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.forceArmed = false }
            return
        }
        deliver(cur)
    }

    private func deliver(_ cur: Pending, route known: PMRoute? = nil) {
        stopRecheck()
        forceArmed = false
        pending = nil
        let dry = dryRun, inputs = routeInputs(cur)
        DispatchQueue.global(qos: .userInitiated).async {
            let route = known ?? inputs.resolve(cur.origin)
            let err = route.backend.send(cur.message, dryRun: dry)
            if dry { Thread.sleep(forTimeInterval: 0.6) }
            Task { @MainActor in
                self.finishSend(item: cur.item, body: cur.body, images: cur.images, parent: cur.parent, fromEditor: cur.fromEditor,
                                error: err, dry: dry, route: route)
            }
        }
    }

    // MARK: Deteksi ketikan di kotak input Claude Code

    enum InputState: Equatable, CustomStringConvertible {
        case empty, typing(String), unknown(String)
        var description: String {
            switch self {
            case .empty: return "empty"
            case .typing(let t): return "typing(\(t.prefix(40)))"
            case .unknown(let w): return "unknown(\(w))"
            }
        }
    }

    /// Backend yang tidak bisa membaca layar (Terminal.app): dianggap kosong, langsung dikirim.
    nonisolated static func readInputState(backend: TerminalBackend) -> InputState {
        guard backend.canRead else {
            if let p = backend.problem() { return .unknown(p) }
            return .empty
        }
        switch backend.read(.visibleANSI) {
        case .success(let screen): return parseInputState(screen)
        case .failure(let e): return .unknown(e.message)
        }
    }

    /// Kotak input Claude Code = baris garis "─" (abu-abu), baris "❯ teks" (+ baris lanjutan), baris garis "─".
    /// Teks ketikan tampil dengan warna default; placeholder tampil redup/abu-abu dan dianggap kosong.
    nonisolated static func parseInputState(_ ansi: String) -> InputState {
        let lines = ansi.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").map(parseLine)
        let rules = lines.indices.filter { i in
            let t = lines[i].plain.trimmingCharacters(in: .whitespaces)
            return t.count >= 20 && t.allSatisfy { $0 == "─" }
        }
        for (a, b) in zip(rules, rules.dropFirst()).reversed() where b > a + 1 {
            guard lines[a + 1].plain.trimmingCharacters(in: .whitespaces).hasPrefix("❯") else { continue }
            let typed = lines[(a + 1)..<b].map(\.typed).joined(separator: "\n")
                .replacingOccurrences(of: "❯", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? .empty : .typing(typed)
        }
        return .unknown("kotak input Claude Code tidak ditemukan di pane")
    }

    /// Satu baris ANSI → teks polos + teks yang tampil "normal" (bukan redup/abu-abu).
    nonisolated static func parseLine(_ line: String) -> (plain: String, typed: String) {
        var plain = "", typed = ""
        var dim = false, inverse = false     // inverse = kursor terminal; tidak dihitung sebagai ketikan
        var fg: [Int]? = nil          // nil = warna default; [r,g,b] atau [idx]
        let chars = Array(line.unicodeScalars)
        var i = 0
        func isGrey(_ c: [Int]?) -> Bool {
            guard let c else { return false }
            if c.count == 3 { return (c.max()! - c.min()!) < 24 && c.max()! < 205 }
            let n = c[0]
            return n == 8 || n == 90 || n == 30 || (232...250).contains(n)
        }
        while i < chars.count {
            let ch = chars[i]
            if ch == "\u{1B}", i + 1 < chars.count {
                let kind = chars[i + 1]
                if kind == "[" {
                    var j = i + 2, params = ""
                    while j < chars.count, !(0x40...0x7E).contains(chars[j].value) { params.unicodeScalars.append(chars[j]); j += 1 }
                    if j < chars.count, chars[j] == "m" {
                        let ps = params.isEmpty ? [0] : params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
                        var k = 0
                        while k < ps.count {
                            switch ps[k] {
                            case 0: dim = false; inverse = false; fg = nil
                            case 7: inverse = true
                            case 27: inverse = false
                            case 2: dim = true
                            case 22: dim = false
                            case 39: fg = nil
                            case 30...37, 90...97: fg = [ps[k]]
                            case 38:
                                if k + 4 < ps.count, ps[k + 1] == 2 { fg = Array(ps[(k + 2)...(k + 4)]); k += 4 }
                                else if k + 2 < ps.count, ps[k + 1] == 5 { fg = [ps[k + 2]]; k += 2 }
                            default: break
                            }
                            k += 1
                        }
                    }
                    i = j + 1
                    continue
                } else if kind == "]" {
                    var j = i + 2
                    while j < chars.count, chars[j] != "\u{07}", !(chars[j] == "\u{1B}") { j += 1 }
                    i = j + (j < chars.count && chars[j] == "\u{1B}" ? 2 : 1)
                    continue
                }
                i += 2
                continue
            }
            plain.unicodeScalars.append(ch)
            typed.unicodeScalars.append(ch == " " || (!dim && !inverse && !isGrey(fg)) ? ch : " ")
            i += 1
        }
        return (plain, typed)
    }

    private func finishSend(item: String?, body: String, images: [String] = [], parent: UUID? = nil, fromEditor: Bool = true,
                            error: String?, dry: Bool, route: PMRoute? = nil) {
        sending = false
        pending = nil
        if fromEditor && error == nil { PMSessionStore.shared.itemPick = nil }
        let status = error != nil ? "gagal" : (dry ? "dry-run" : "terkirim")
        DebugLog.write("prompt send status=\(status) item=\(item ?? "umum") to=\(route.map { "\($0.backend.label) (\($0.source.rawValue))" } ?? "-") error=\(error ?? "-")")
        var entry = PromptHistoryEntry(date: Date(), item: item, text: body, status: status, error: error)
        if !images.isEmpty { entry.images = images }
        entry.parent = parent
        if let r = route, r.isSession, let pane = r.pane {
            entry.pane = pane
            entry.paneBackend = r.paneBackend?.rawValue
            entry.tab = r.tab
        }
        history.insert(entry, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        saveHistory()
        // Tunggu balasan PM (dry-run hanya kalau layar palsu dipasang untuk uji).
        if error == nil && (!dry || replies.fakeScreenPath != nil) {
            replies.watch(entryID: entry.id, message: Self.message(item: item, text: body, images: images), item: item,
                          backend: route?.backend, pane: route?.isSession == true ? route?.pane : nil)
        }
        let to = route.flatMap { $0.isSession ? $0.tab ?? $0.pane : nil }.map { " → \($0)" } ?? ""
        if let error {
            feedback = Feedback(ok: false, message: (route?.note.map { $0 + ". " } ?? "") + error)
        } else {
            // Dialihkan (pane asal / pemilik tugas sudah tidak ada): tetap terkirim, catatannya ditampilkan.
            feedback = route?.note.map { Feedback(ok: false, message: $0) }
                ?? Feedback(ok: true, message: dry ? "Dry-run: perintah dicatat, tidak dikirim" : "Terkirim ke PM\(to) ✓")
            // Teks hanya dikosongkan kalau tidak diubah selama pengiriman.
            if fromEditor {
                if text.trimmingCharacters(in: .whitespacesAndNewlines) == body { text = "" }
                if attachments.map(\.path) == images { attachments = [] }
            }
            refreshStatus(force: true)
        }
    }

    func updateEntry(_ id: UUID, _ change: (inout PromptHistoryEntry) -> Void) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        var e = history[i]
        change(&e)
        guard e != history[i] else { return }
        history[i] = e
        saveHistory()
    }

    func reuse(_ e: PromptHistoryEntry) {
        guard !sending else { return }
        text = e.text
        selectedItem = e.item
    }

    func quick(_ t: PromptTemplate) {
        text = t.text
        textView?.window?.makeFirstResponder(textView)
    }

    // MARK: Status PM

    /// Hanya membaca status kalau jendela widget benar-benar terlihat (dan backend bisa membaca).
    func refreshStatus(force: Bool = false) {
        guard !statusInFlight else { return }
        guard force || (window?.isVisible == true && window?.occlusionState.contains(.visible) == true) else { return }
        let backend = backend
        guard backend.canRead else { pmStatus = nil; pmError = backend.problem(); return }
        statusInFlight = true
        DispatchQueue.global(qos: .utility).async {
            var status: String?, err: String?
            switch backend.status() {
            case .success(let s): status = s
            case .failure(let e): err = e.message
            }
            Task { @MainActor in
                self.statusInFlight = false
                self.pmStatus = status
                self.pmError = err
            }
        }
    }

    func visibilityChanged() {
        if window?.isVisible == true && window?.occlusionState.contains(.visible) == true { refreshStatus() }
    }

    // MARK: Riwayat

    private func loadHistory() {
        guard let data = try? Data(contentsOf: Self.historyURL) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        history = Array(((try? dec.decode([PromptHistoryEntry].self, from: data)) ?? []).prefix(Self.historyLimit))
    }

    private func saveHistory() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(history) { try? data.write(to: Self.historyURL, options: .atomic) }
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "HH.mm"; return f
    }()
}

// MARK: - Editor teks (Enter = baris baru, ⌘↩ = kirim)

struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    var font: NSFont
    var color: NSColor
    var store: PromptStore
    var onSubmit: () -> Void

    final class TV: NSTextView {
        var onSubmit: () -> Void = {}
        /// Gambar dari tempel (⌘V) / drop masuk sebagai lampiran, bukan teks.
        var onImages: (NSPasteboard) -> Bool = { _ in false }
        override func paste(_ sender: Any?) {
            if onImages(NSPasteboard.general) { return }
            super.paste(sender)
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            if onImages(sender.draggingPasteboard) { return true }
            return super.performDragOperation(sender)
        }
        private func isSubmit(_ e: NSEvent) -> Bool {
            (e.keyCode == 36 || e.keyCode == 76) && e.modifierFlags.contains(.command)
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if window?.firstResponder === self, isSubmit(event) { onSubmit(); return true }
            // App tanpa menu Edit: ⌘V/⌘C/⌘X/⌘A/⌘Z tidak pernah sampai ke NSTextView, jadi ditangani di sini.
            // ⌘V juga berlaku saat jendela widget key tapi fokus belum di editor (gambar → lampiran).
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if let w = window, flags == .command || flags == [.command, .shift],
               let ch = event.charactersIgnoringModifiers?.lowercased() {
                let mine = w.firstResponder === self
                switch (ch, flags == .command) {
                case ("v", true):
                    if !mine && !(w.firstResponder is NSText) { w.makeFirstResponder(self) }
                    if w.firstResponder === self { paste(nil); return true }
                case ("c", true) where mine: copy(nil); return true
                case ("x", true) where mine: cut(nil); return true
                case ("a", true) where mine: selectAll(nil); return true
                case ("z", true) where mine: undoManager?.undo(); return true
                case ("z", false) where mine: undoManager?.redo(); return true
                default: break
                }
            }
            return super.performKeyEquivalent(with: event)
        }
        override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            if onImages(pboard) { return true }
            return super.readSelection(from: pboard, type: type)
        }
        override func keyDown(with event: NSEvent) {
            if isSubmit(event) { onSubmit(); return }
            super.keyDown(with: event)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView
        init(_ p: PromptTextView) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let tv = TV(frame: .zero)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.delegate = context.coordinator
        scroll.documentView = tv
        apply(tv)
        tv.string = text
        store.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? TV else { return }
        apply(tv)
        if tv.string != text { tv.string = text }
        store.textView = tv
    }

    private func apply(_ tv: TV) {
        tv.onSubmit = onSubmit
        let st = store
        tv.onImages = { pb in MainActor.assumeIsolated { st.takeImages(from: pb) } }
        tv.font = font
        tv.textColor = color
        tv.insertionPointColor = color
        tv.typingAttributes = [.font: font, .foregroundColor: color]
    }
}

/// Memberi tahu store jendela mana yang menampung widget dan kapan terlihat/tertutup.
struct WindowVisibilityProbe: NSViewRepresentable {
    let store: PromptStore
    final class V: NSView {
        weak var store: PromptStore?
        private var obs: [NSObjectProtocol] = []
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            obs.forEach(NotificationCenter.default.removeObserver)
            obs = []
            store?.window = window
            guard let w = window else { return }
            obs.append(NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                              object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.store?.visibilityChanged() }
            })
            DispatchQueue.main.async { self.store?.visibilityChanged() }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        deinit { obs.forEach(NotificationCenter.default.removeObserver) }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.store = store; return v }
    func updateNSView(_ v: V, context: Context) { v.store = store }
}

// MARK: - Widget

struct PromptWidget: View {
    @Environment(\.palette) var p
    @ObservedObject var store: PromptStore
    @ObservedObject var audit: AuditStore
    /// Kabar dari PM (`deskctl notify`) ikut tampil di riwayat sebagai gelembung "PM".
    @ObservedObject var msgs = PMMessageStore.shared
    @ObservedObject var pmSessions = PMSessionStore.shared

    enum SideRow: Identifiable {
        case entry(PromptHistoryEntry), msg(PMMessage)
        var id: String { switch self { case .entry(let e): return e.id.uuidString; case .msg(let m): return "pm-" + m.id } }
        var date: Date { switch self { case .entry(let e): return e.date; case .msg(let m): return m.at } }
    }
    /// Riwayat prompt + kabar PM (10 terakhir), terbaru di atas.
    var sideRows: [SideRow] {
        (store.history.map(SideRow.entry) + msgs.messages.prefix(10).map(SideRow.msg)).sorted { $0.date > $1.date }
    }

    var body: some View {
        Group {
            if p.isComic { comicBody } else { classicBody }
        }
        .background(WindowVisibilityProbe(store: store))
        // Drop gambar di mana saja pada widget (di atas editor ditangani NSTextView).
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { _ in
            store.takeImages(from: NSPasteboard(name: .drag))
        }
        .onChange(of: audit.items) { _, items in
            if let s = store.selectedItem, !items.contains(where: { $0.id == s }) { store.selectedItem = nil }
        }
    }

    var selectedTask: String {
        guard let id = store.selectedItem else { return "Umum — pesan tanpa item tertentu" }
        return audit.items.first { $0.id == id }.map { "#\($0.id) \($0.task)" } ?? "#\(id)"
    }

    var pmLabel: (text: String, color: Color) {
        if store.pmError != nil {
            return (store.backend.problem() != nil ? "Atur target PM" : "PM tidak terbaca", p.isComic ? Comic.red : Color(hex: 0xFF7A8A))
        }
        if !store.backend.canRead { return ("PM via \(store.backend.label)", p.line) }
        switch store.pmStatus {
        case "working": return ("PM sibuk", p.isComic ? Comic.yellow : Color(hex: 0xFFC65C))
        case "idle", "done": return ("PM siap", Color(hex: 0x7BD389))
        case "blocked": return ("PM menunggu izin", p.isComic ? Comic.red : Color(hex: 0xFF7A8A))
        case nil: return ("PM …", p.line)
        default: return ("PM ?", p.line)
        }
    }

    var sendLabel: String { store.sending ? "Mengirim…" : "Kirim ⌘↩" }

    // MARK: Klasik (Pastel / Anime)

    var classicBody: some View {
        WidgetCard(emoji: p.isAnime ? "🕊️" : "💬", title: "Prompt Audit", accent: p.accent) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    itemChips
                    Text(selectedTask).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).lineLimit(1)
                    attachmentsRow
                    editor
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.notesFill))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(p.line.opacity(0.7), lineWidth: 1))
                    if store.pending != nil { pendingBar } else { quickChips }
                    HStack(spacing: 8) {
                        feedbackText
                        Spacer(minLength: 0)
                        attachButton
                        Button(action: { store.send() }) { Text(sendLabel) }
                            .buttonStyle(PillButtonStyle(fill: p.soft, selected: store.canSend))
                            .disabled(!store.canSend)
                            .help("Kirim ke sesi PM (⌘↩)")
                    }
                }
                .frame(maxWidth: .infinity)
                sidePanel.frame(width: 160)
            }
        }
    }

    private var itemChips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    chip("Umum", id: nil, done: false, running: false).id(PromptChipGroups.generalAnchor)
                    ForEach(PromptChipGroups.groups(audit.items)) { g in
                        Text(g.label)
                            .font(p.isComic ? Comic.bold(9) : Theme.font(9, .semibold))
                            .foregroundStyle(p.isComic ? Comic.ink.opacity(0.6) : p.inkSoft)
                            .lineLimit(1).fixedSize()
                            .padding(.leading, 4)
                        ForEach(g.items) { chip($0.isCancelled ? "#\($0.id) ✖" : "#\($0.id)", id: $0.id, done: $0.isClosed && !$0.isCancelled,
                                                faded: $0.isCancelled, running: $0.isRunning, help: $0.task).id($0.id) }
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollIndicators(.never)
            .onAppear { revealSelected(proxy, animated: false) }
            .onChange(of: store.selectedItem) { _, _ in revealSelected(proxy, animated: true) }
        }
    }

    /// Geser deretan chip supaya chip terpilih terlihat (tugas lama bisa jauh di kanan).
    private func revealSelected(_ proxy: ScrollViewProxy, animated: Bool) {
        let target = store.selectedItem ?? PromptChipGroups.generalAnchor
        DispatchQueue.main.async {
            if animated { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) } }
            else { proxy.scrollTo(target, anchor: .center) }
        }
    }

    @ViewBuilder
    private func chip(_ label: String, id: String?, done: Bool, faded: Bool = false, running: Bool, help: String = "Pesan umum ke PM") -> some View {
        let sel = store.selectedItem == id
        Button(action: { store.selectedItem = id }) {
            HStack(spacing: 3) {
                if running { Circle().fill(sel ? (p.isComic ? Comic.ink : .white) : p.accent).frame(width: 5, height: 5) }
                Text(done ? "\(label) ✓" : label)
            }
        }
        .buttonStyle(.plain)
        .modifier(ChipLook(selected: sel, faded: (done || faded) && !sel))
        .help(help)
    }

    /// Status pesan yang menunggu: sedang memeriksa / terminal PM diketik / format tak dikenali.
    @ViewBuilder
    private var pendingBar: some View {
        if let pend = store.pending {
            let (msg, warn): (String, Bool) = {
                switch pend.phase {
                case .checking: return ("Memeriksa terminal PM…", false)
                case .waiting:
                    let s = Int(store.now.timeIntervalSince(pend.since))
                    return ("Terminal PM sedang diketik — menunggu… \(s / 60):\(String(format: "%02d", s % 60))", false)
                case .confirm(let why): return ("Tidak bisa cek terminal PM (\(why)). Kirim tetap?", true)
                }
            }()
            HStack(spacing: 6) {
                if case .checking = pend.phase {} else if case .waiting = pend.phase { ProgressView().controlSize(.mini) }
                Text(store.forceArmed ? "Yakin? Ketikan di terminal PM bisa ikut terkirim" : msg)
                    .font(p.isComic ? Comic.bold(11) : Theme.font(10, .semibold))
                    .foregroundStyle(warn || store.forceArmed ? (p.isComic ? Comic.red : Color(hex: 0xFF7A8A))
                                                              : (p.isComic ? Comic.ink : p.inkSoft))
                    .lineLimit(2)
                    .help(pend.phase.helpText)
                Spacer(minLength: 0)
                if pend.phase != .checking {
                    Button(store.forceArmed ? "Ya, kirim" : (warn ? "Kirim tetap" : "Kirim sekarang")) { store.forceSend() }
                        .buttonStyle(.plain)
                        .modifier(ChipLook(selected: store.forceArmed, faded: false, small: true))
                }
                Button("Batal") { store.cancelPending() }
                    .buttonStyle(.plain)
                    .modifier(ChipLook(selected: false, faded: false, small: true))
            }
        }
    }

    private var quickChips: some View {
        HStack(spacing: 4) {
            ForEach(PromptStore.templates, id: \.label) { q in
                Button(q.label) { store.quick(q) }
                    .buttonStyle(.plain)
                    .modifier(ChipLook(selected: false, faded: false, small: true))
            }
            Spacer(minLength: 0)
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            PromptTextView(text: $store.text,
                           font: p.isComic ? (NSFont(name: "ChalkboardSE-Regular", size: 13) ?? .systemFont(ofSize: 13))
                                           : roundedFont(13),
                           color: NSColor(p.isComic ? Comic.ink : p.ink),
                           store: store,
                           onSubmit: { store.send() })
            if store.text.isEmpty {
                Text("Tulis instruksi untuk PM… (Enter = baris baru, ⌘↩ = kirim)")
                    .font(p.isComic ? Comic.hand(12) : Theme.font(12))
                    .foregroundStyle((p.isComic ? Comic.ink : p.inkSoft).opacity(0.55))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func roundedFont(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }

    @ViewBuilder
    private var feedbackText: some View {
        if store.sending && store.pending == nil {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(store.dryRun ? "dry-run…" : "mengirim \(store.route.shortLabel)…")
            }
            .font(p.isComic ? Comic.bold(11) : Theme.font(10, .semibold))
            .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
        } else if let f = store.feedback {
            Text((f.ok ? "" : "⚠︎ ") + f.message)
                .font(p.isComic ? Comic.bold(11) : Theme.font(10, .semibold))
                .foregroundStyle(f.ok ? (p.isComic ? Comic.ink : p.inkSoft) : (p.isComic ? Comic.red : Color(hex: 0xFF7A8A)))
                .lineLimit(2)
                .help(f.message)
        }
    }

    /// Tujuan prompt ("→ widget") + pemilih sesi PM lain (pm-sessions.json).
    private var sessionPicker: some View {
        let r = store.route
        let sessions = pmSessions.sessions
        let owner = TaskOwners.owner(item: store.selectedItem)
        let item = store.selectedItem ?? ""
        let override = pmSessions.itemPick.flatMap { $0.item == item ? $0.pane : nil }
        let pick = owner == nil ? pmSessions.effectivePick : override
        let help: String = {
            switch r.source {
            case .owner: return "Tugas #\(item) milik tab ini (\(r.pane ?? "")): terakhir dikerjakan di sana. Klik untuk kirim ke sesi lain sekali ini."
            case .picked: return "Dikirim ke sesi PM yang kamu pilih (\(r.pane ?? "")). Klik untuk ganti."
            case .active: return "Dikirim ke sesi PM yang terakhir kamu pakai (\(r.pane ?? "")). Klik untuk pilih sesi lain."
            case .fixed: return "terminal.follow = fixed: selalu ke terminal.target (\(r.backend.label))."
            default: return "Belum ada sesi PM tercatat; dikirim ke terminal.target (\(r.backend.label)).\nAtur: deskctl config set-backend <herdr|tmux|terminal> <target>"
            }
        }()
        return Menu {
            if let owner {
                Button((override == nil ? "✓ " : "") + "Pemilik #\(item) (\(owner.label))") { pmSessions.itemPick = nil }
            } else {
                Button((pick == nil ? "✓ " : "") + "Ikuti sesi aktif" + (pmSessions.active.map { " (\($0.label))" } ?? "")) {
                    pmSessions.pick = nil
                }
            }
            if !sessions.isEmpty { Divider() }
            ForEach(sessions) { s in
                Button((pick == s.pane ? "✓ " : "") + s.label + "  ·  " + s.pane + (s.workspace.map { "  ·  \($0)" } ?? "")) {
                    if owner == nil { pmSessions.pick = s.pane } else { pmSessions.itemPick = (item, s.pane) }
                }
            }
            if sessions.isEmpty {
                Text("Belum ada sesi PM tercatat (hook deskctl)")
            }
        } label: {
            Text(r.shortLabel + (sessions.count > 1 || pick != nil ? " ▾" : ""))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle((p.isComic ? Comic.ink : p.inkSoft).opacity(0.8))
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHand()
        .help(help)
        .onAppear { pmSessions.reload(force: true) }
    }

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(pmLabel.color).frame(width: 7, height: 7)
                Text(pmLabel.text).font(p.isComic ? Comic.title(13) : Theme.font(11, .bold))
                    .foregroundStyle(p.isComic ? Comic.ink : p.ink).lineLimit(1)
            }
            .help(store.pmError ?? "Status pane PM, diperbarui tiap 5 dtk")
            HStack(spacing: 4) {
                sessionPicker
                if store.dryRun {
                    Text("DRY-RUN").font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundStyle(p.isComic ? Comic.ink : .white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(p.isComic ? Comic.yellow : p.accent))
                }
            }
            Text(p.isComic ? "RIWAYAT" : "Riwayat")
                .font(p.isComic ? Comic.title(12) : Theme.font(10, .bold))
                .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
                .padding(.top, 4)
            if sideRows.isEmpty {
                Text("Belum ada prompt").font(p.isComic ? Comic.hand(11) : Theme.font(10))
                    .foregroundStyle((p.isComic ? Comic.ink : p.inkSoft).opacity(0.7))
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(sideRows) { r in
                        switch r {
                        case .entry(let e): historyRow(e)
                        case .msg(let m): PMMessageBubble(m: m)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func historyRow(_ e: PromptHistoryEntry) -> some View {
        let icon = e.status == "terkirim" ? "✓" : e.status == "gagal" ? "⚠︎" : "◌"
        let bad = e.status == "gagal"
        let lit = store.highlightReply == e.id
        return VStack(alignment: .leading, spacing: 3) {
            Button(action: { store.reuse(e) }) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(PromptStore.timeFmt.string(from: e.date)).monospacedDigit()
                        Text(e.item.map { "#\($0)" } ?? "Umum")
                        Spacer(minLength: 0)
                        Text("\(icon) \(e.status)")
                            .foregroundStyle(bad ? (p.isComic ? Comic.red : Color(hex: 0xFF7A8A)) : (p.isComic ? Comic.ink : p.inkSoft))
                    }
                    .font(p.isComic ? Comic.bold(10.5) : Theme.font(9.5, .bold))
                    .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
                    Text(e.text.isEmpty ? "(gambar)" : e.text).font(p.isComic ? Comic.hand(10.5) : Theme.font(10.5))
                        .foregroundStyle(p.isComic ? Comic.ink : p.ink)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help((e.error.map { "Gagal: \($0)\n" } ?? "") + "Klik untuk memakai teks ini lagi")
            if let imgs = e.images, !imgs.isEmpty {
                HStack(spacing: 3) {
                    ForEach(imgs, id: \.self) { thumb(URL(fileURLWithPath: $0), size: 22) }
                }
            }
            if e.reply != nil || e.replyState == "menunggu" { replyBubble(e) }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(historyBackground)
        .overlay {
            if lit {
                if p.isComic { Rectangle().strokeBorder(Comic.red, lineWidth: 2.5) }
                else { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.accent, lineWidth: 1.5) }
            }
        }
    }

    // MARK: Lampiran

    /// Thumbnail gambar (dari file PNG lampiran); file hilang → ikon.
    private func thumb(_ u: URL, size: CGFloat) -> some View {
        Group {
            if let img = NSImage(contentsOf: u) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").font(.system(size: size * 0.45)).foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: p.isComic ? 0 : size * 0.22, style: .continuous))
        .overlay {
            if p.isComic { Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5) }
            else { RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).strokeBorder(p.line, lineWidth: 1) }
        }
        .help(u.lastPathComponent)
    }

    /// Lampiran yang akan dikirim (bisa dihapus dengan ✕). Tempel ⌘V, drop, atau 📎.
    @ViewBuilder
    private var attachmentsRow: some View {
        if !store.attachments.isEmpty {
            HStack(spacing: 6) {
                ForEach(store.attachments, id: \.self) { u in
                    thumb(u, size: 40)
                        .overlay(alignment: .topTrailing) {
                            Button(action: { store.removeAttachment(u) }) {
                                Image(systemName: "xmark").font(.system(size: 7, weight: .black))
                                    .foregroundStyle(.white)
                                    .frame(width: 15, height: 15)
                                    .background(p.isComic ? AnyShapeStyle(Comic.red) : AnyShapeStyle(p.accent), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .offset(x: 5, y: -5)
                            .help("Hapus lampiran")
                        }
                }
                Text("\(store.attachments.count)/\(PromptStore.maxImages) gambar")
                    .font(p.isComic ? Comic.bold(10.5) : Theme.font(9.5, .semibold))
                    .foregroundStyle(p.isComic ? Comic.ink.opacity(0.7) : p.inkSoft)
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
        }
    }

    private var attachButton: some View {
        Button(action: { store.chooseImages() }) { Text("📎") }
            .buttonStyle(.plain)
            .modifier(ChipLook(selected: false, faded: store.attachments.count >= PromptStore.maxImages, small: true))
            .disabled(store.sending || store.attachments.count >= PromptStore.maxImages)
            .help("Lampirkan gambar (png/jpg/heic, maks. \(PromptStore.maxImages)). Bisa juga ⌘V atau drag & drop.")
    }

    /// Balasan PM di bawah prompt: 3 baris pertama; klik membuka balasan penuh.
    private func replyBubble(_ e: PromptHistoryEntry) -> some View {
        let waiting = e.replyState == "menunggu"
        let first = e.reply.map { PMReplyParser.snippet($0, max: 160) } ?? ""
        return Button(action: { PromptReplyPopup.open(e.id, focusReply: ReplyChoices.isQuestion(e.reply ?? "")) }) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text("↳ PM").font(p.isComic ? Comic.title(10.5) : Theme.font(9.5, .heavy))
                    if let at = e.replyAt { Text(PromptStore.timeFmt.string(from: at)).monospacedDigit() }
                    if waiting { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10) }
                    Spacer(minLength: 0)
                    if e.reply != nil { Text(ReplyChoices.isQuestion(e.reply ?? "") ? "balas ›" : "buka ›") }
                }
                .font(p.isComic ? Comic.bold(10) : Theme.font(9, .bold))
                .foregroundStyle(p.isComic ? Comic.ink : p.accent)
                Text(first.isEmpty ? "menunggu balasan…" : first)
                    .font(p.isComic ? Comic.hand(10) : Theme.font(10))
                    .foregroundStyle(p.isComic ? Comic.ink.opacity(0.85) : p.ink.opacity(0.85))
                    .lineLimit(3).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if p.isComic { Rectangle().fill(Comic.cyan.opacity(0.25)) }
                else { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.accent.opacity(p.isAnime ? 0.22 : 0.12)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help(e.reply == nil ? "Menunggu balasan PM" : "Klik untuk membaca balasan penuh")
    }

    @ViewBuilder
    private var historyBackground: some View {
        if p.isComic {
            Rectangle().fill(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
        } else {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.rowFill)
        }
    }

    // MARK: Komik

    var comicBody: some View {
        ComicPanel(caption: "Prompt PM!", captionColor: Comic.cyan, tilt: 0.4) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    itemChips
                    Text(selectedTask).font(Comic.handBold(11)).foregroundStyle(Comic.ink).lineLimit(1)
                    attachmentsRow
                    editor
                        .background(Color.white)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
                    if store.pending != nil { pendingBar } else { quickChips }
                    HStack(spacing: 8) {
                        feedbackText
                        Spacer(minLength: 0)
                        attachButton
                        Button(action: { store.send() }) { Text(store.sending ? "KIRIM…" : "KIRIM! ⌘↩") }
                            .buttonStyle(StickerButtonStyle(fill: store.canSend ? Comic.red : .white,
                                                            text: store.canSend ? .white : Comic.ink.opacity(0.5),
                                                            size: 14, tilt: -2))
                            .disabled(!store.canSend)
                            .padding(.trailing, 3)
                    }
                }
                .frame(maxWidth: .infinity)
                sidePanel.frame(width: 170)
            }
        }
    }
}

/// Penampilan chip item / aksi cepat untuk tiap tema.
private struct ChipLook: ViewModifier {
    @Environment(\.palette) private var p
    var selected: Bool
    var faded: Bool
    var small = false
    func body(content: Content) -> some View {
        if p.isComic {
            content
                .font(Comic.title(small ? 11 : 12.5))
                .foregroundStyle(selected ? .white : Comic.ink)
                .padding(.horizontal, small ? 5 : 6).padding(.vertical, 1)
                .background(selected ? Comic.red : (small ? Comic.yellow : .white))
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.8))
                .opacity(faded ? 0.5 : 1)
        } else {
            content
                .font(Theme.font(small ? 10 : 10.5, .bold))
                .foregroundStyle(selected ? Color.white : p.ink)
                .padding(.horizontal, small ? 7 : 8).padding(.vertical, small ? 3 : 3.5)
                .background(Capsule().fill(selected ? p.accent : (small ? p.chipFill : p.soft)))
                .opacity(faded ? 0.55 : 1)
        }
    }
}

// MARK: - Uji otomatis (hanya dengan --debug)

/// Membaca AppPaths.support/prompt-test.txt (satu perintah per baris):
/// `item <id|umum>`, `text <teks>`, `type <teks>` (lewat NSTextView), `quick <n>`, `send`, `cmdenter`
/// (⌘↩ sintetis ke editor), `dryrun on|off`, `theme pastel|anime|comic` (tanpa ganti wallpaper), `status`.
@MainActor
enum PromptDebug {
    static let url = AppPaths.support.appendingPathComponent("prompt-test.txt")
    private static var timer: Timer?

    static func start(_ store: PromptStore) {
        guard DebugLog.enabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { poll(store) }
        }
    }

    private static func poll(_ store: PromptStore) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        for line in text.split(separator: "\n") {
            let s = String(line)
            let cmd = s.split(separator: " ").first.map(String.init) ?? ""
            let rest = s.dropFirst(cmd.count).trimmingCharacters(in: .whitespaces)
            DebugLog.write("prompt test: \(s)")
            switch cmd {
            case "item": store.selectedItem = rest.lowercased() == "umum" ? nil : rest
            case "text": store.text = rest
            case "type":
                store.textView?.window?.makeFirstResponder(store.textView)
                store.textView?.insertText(rest, replacementRange: store.textView?.selectedRange() ?? NSRange())
            case "quick": if let i = Int(rest), PromptStore.templates.indices.contains(i) { store.quick(PromptStore.templates[i]) }
            case "send": store.send()
            case "cmdenter", "enter":
                guard let tv = store.textView, let w = tv.window else { break }
                w.makeFirstResponder(tv)
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero,
                                            modifierFlags: cmd == "cmdenter" ? [.command] : [],
                                            timestamp: 0, windowNumber: w.windowNumber, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r",
                                            isARepeat: false, keyCode: 36) {
                    if !(cmd == "cmdenter" && tv.performKeyEquivalent(with: e)) { tv.keyDown(with: e) }
                }
            case "dryrun": store.dryRunOverride = rest == "on" ? true : rest == "off" ? false : nil
            case "theme": if let k = ThemeKind(rawValue: rest) { ThemeManager.shared.apply(k, setWallpaper: false) }
            case "status": store.refreshStatus(force: true)
            case "fake":   // fake empty|typing|unknown|off — hasil palsu cek kotak input
                store.fakeInput = rest == "empty" ? .empty : rest == "typing" ? .typing("(uji)") :
                                  rest == "unknown" ? .unknown("uji") : nil
            case "replyfake":    // replyfake <path|off> — layar PM palsu dari file sampel `herdr pane read`
                store.replies.fakeScreenPath = rest == "off" ? nil : rest
            case "replystatus":  // replystatus working|idle|off — status PM palsu
                store.replies.fakeStatus = rest == "off" ? nil : rest
            case "replypoll": store.replies.poll()
            case "replyopen":    // replyopen <n> — buka balasan riwayat ke-n (0 = terbaru)
                if let i = Int(rest), store.history.indices.contains(i) { PromptReplyPopup.open(store.history[i].id, focusReply: true) }
            case "replyclose": PromptReplyPopup.close()
            case "attach":       // attach <path gambar> — uji lampiran tanpa clipboard
                store.addImageFiles([URL(fileURLWithPath: rest)])
            case "attachclear": store.attachments.forEach(store.removeAttachment)
            case "pastetest":    // pastetest png|file <path> — ⌘V sintetis dengan gambar di clipboard; isi clipboard dipulihkan
                let a = rest.split(separator: " ", maxSplits: 1).map(String.init)
                guard a.count == 2, let tv = store.textView, let w = tv.window else { break }
                let pb = NSPasteboard.general
                let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
                    item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
                }
                pb.clearContents()
                if a[0] == "png", let d = try? Data(contentsOf: URL(fileURLWithPath: a[1])) {
                    pb.setData(d, forType: .png)
                } else if a[0] == "text" {
                    pb.setString(a[1], forType: .string)
                } else {
                    pb.writeObjects([URL(fileURLWithPath: a[1]) as NSURL])
                }
                let before = store.attachments.count
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                            windowNumber: w.windowNumber, context: nil, characters: "v",
                                            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) {
                    _ = tv.performKeyEquivalent(with: e)
                }
                DebugLog.write("pastetest \(a[0]): lampiran \(before) -> \(store.attachments.count), teks=\(store.text.debugDescription)")
                pb.clearContents()
                let items = saved.map { pairs -> NSPasteboardItem in
                    let it = NSPasteboardItem(); pairs.forEach { it.setData($0.1, forType: $0.0) }; return it
                }
                if !items.isEmpty { pb.writeObjects(items) }
                DebugLog.write("pastetest: clipboard dipulihkan (\(items.count) item)")
            case "replysend":    // replysend <n>|<teks> — balas percakapan riwayat ke-n lewat jalur popup
                let a = rest.components(separatedBy: "|")
                if a.count == 2, let i = Int(a[0]), store.history.indices.contains(i) {
                    let e = store.history[i]
                    store.sendReply(a[1], item: store.thread(of: e.id).first?.item, thread: e.parent ?? e.id)
                }
            case "replychoices": // replychoices <n> — log pilihan yang terdeteksi di balasan riwayat ke-n
                if let i = Int(rest), store.history.indices.contains(i) {
                    let t = store.history[i].reply ?? ""
                    DebugLog.write("reply choices: q=\(ReplyChoices.isQuestion(t)) " + ReplyChoices.parse(t).map(\.label).joined(separator: " | "))
                }
            case "msgsnap":      // msgsnap <tema> <n> <out.png> — popup kabar PM ke-n (0 = terbaru), offscreen
                let a = rest.split(separator: " ", maxSplits: 2).map(String.init)
                if a.count == 3, let k = ThemeKind(rawValue: a[0]), let i = Int(a[1]), PMMessageStore.shared.messages.indices.contains(i) {
                    let card = PMMessageCard(prompt: store, id: PMMessageStore.shared.messages[i].id)
                    let size = NSHostingView(rootView: card.environment(\.palette, k.palette)).fittingSize
                    AuditDebug.render(card, k, NSSize(width: size.width + 40, height: size.height + 40), URL(fileURLWithPath: a[2]))
                }
            case "replysnap":    // replysnap <tema> <n> <out.png> — render popup balasan offscreen
                let a = rest.split(separator: " ", maxSplits: 2).map(String.init)
                if a.count == 3, let k = ThemeKind(rawValue: a[0]), let i = Int(a[1]), store.history.indices.contains(i) {
                    let e = store.history[i]
                    let card = PromptReplyCard(store: store, root: e.parent ?? e.id)
                    let size = NSHostingView(rootView: card.environment(\.palette, k.palette)).fittingSize
                    AuditDebug.render(card, k, NSSize(width: size.width + 40, height: size.height + 40), URL(fileURLWithPath: a[2]))
                }
            case "replynotify":  // replynotify <n> — simulasikan klik notifikasi
                if let i = Int(rest), store.history.indices.contains(i) {
                    PromptReplyPopup.showFromNotification(store.history[i].id.uuidString)
                }
            case "replyparse":   // replyparse <file>|<pesan>
                let a = rest.components(separatedBy: "|")
                if a.count == 2, let raw = try? String(contentsOfFile: a[0], encoding: .utf8) {
                    let r = PMReplyParser.parse(raw, message: a[1])
                    DebugLog.write("reply parse found=\(r.promptFound) other=\(r.otherPromptAfter) blocks=\(r.blocks.count)\n---\n\(r.text)\n---")
                }
            case "force": store.forceSend()
            case "cancel": store.cancelPending()
            case "parsefile":
                if let raw = try? String(contentsOfFile: rest, encoding: .utf8) {
                    DebugLog.write("prompt parsefile \((rest as NSString).lastPathComponent): \(PromptStore.parseInputState(raw))")
                }
            case "checkinput":
                let t = store.backend
                DispatchQueue.global().async {
                    let st = PromptStore.readInputState(backend: t)
                    DebugLog.write("prompt checkinput \(t.label): \(st)")
                }
            case "snapshot":
                // `snapshot <tema> <path.png>`: render offscreen dengan tema lain tanpa mengubah tema aktif.
                let a = rest.split(separator: " ", maxSplits: 1).map(String.init)
                if a.count == 2, let k = ThemeKind(rawValue: a[0]) { snapshot(store, k, URL(fileURLWithPath: a[1])) }
            default: break
            }
            DebugLog.write("prompt state: text=\(store.text.debugDescription) item=\(store.selectedItem ?? "umum") sending=\(store.sending) pending=\(store.pending.map { "\($0.phase)" } ?? "-")")
        }
    }

    private static var keep: [NSWindow] = []

    private static func snapshot(_ store: PromptStore, _ k: ThemeKind, _ out: URL) {
        let spec = Layouts.spec("prompt", k)
        let size = NSSize(width: spec.cardSize.width + Theme.shadowPad * 2, height: spec.cardSize.height + Theme.shadowPad * 2)
        let copy = PromptStore(snapshotOf: store)
        let bg = k.wallpaper.flatMap { NSImage(contentsOf: $0) }
        let view = PromptWidget(store: copy, audit: AuditStore()).environment(\.palette, k.palette)
            .frame(width: size.width, height: size.height)
            .background {
                if let bg {
                    Image(nsImage: bg).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height).clipped()
                }
            }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: k == .anime ? .darkAqua : .aqua)
        w.contentView = host
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
            }
            DebugLog.write("prompt snapshot \(k.rawValue) -> \(out.path)")
            keep.removeAll { $0 === w }
            _ = copy
        }
    }
}

extension PromptStore.Pending.Phase {
    var helpText: String {
        switch self {
        case .checking: return "Membaca kotak input di pane PM"
        case .waiting(let t): return "Ketikan di terminal PM: \(t)\nPesan dikirim otomatis begitu kotak input kosong (maks. 10 menit)."
        case .confirm(let w): return w
        }
    }
}

// MARK: - Chip tugas per tanggal (widget Prompt)

/// Kelompok chip tugas: tanggal terbaru dulu ("Hari ini", "Kemarin", "9 Des", "9 Des 2025"), di dalamnya tugas
/// terbaru dulu, lalu "Lainnya" (tanpa tanggal) di akhir. Tanggal = `createdAt` (cadangan `startedAt`), supaya chip
/// tidak berpindah kelompok setiap ada aktivitas. Aturan yang sama ada di web/chip-groups.js.
enum PromptChipGroups {
    static let generalAnchor = "__umum__"

    struct Group: Identifiable, Equatable {
        /// "yyyy-MM-dd" (zona waktu lokal), atau "" untuk "Lainnya".
        var id: String
        var label: String
        var items: [AuditItem]
    }

    static func day(of it: AuditItem) -> Date? { it.createdAt ?? it.startedAt }

    static func groups(_ items: [AuditItem], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        var byDay: [Date: [AuditItem]] = [:]
        var other: [AuditItem] = []
        for it in items {
            if let d = day(of: it) { byDay[calendar.startOfDay(for: d), default: []].append(it) } else { other.append(it) }
        }
        let keyFmt = DateFormatter()
        keyFmt.calendar = calendar
        keyFmt.timeZone = calendar.timeZone
        keyFmt.locale = Locale(identifier: "en_US_POSIX")
        keyFmt.dateFormat = "yyyy-MM-dd"
        var out = byDay.keys.sorted(by: >).map { d in
            Group(id: keyFmt.string(from: d), label: label(d, now: now, calendar: calendar),
                  items: byDay[d]!.sorted { a, b in
                      let da = day(of: a)!, db = day(of: b)!
                      return da != db ? da > db : idOrder(a.id, b.id)
                  })
        }
        if !other.isEmpty { out.append(Group(id: "", label: "Lainnya", items: other.sorted { idOrder($0.id, $1.id) })) }
        return out
    }

    /// Label hari: "Hari ini" / "Kemarin" / "9 Des" / "9 Des 2025" (tahun hanya kalau beda tahun).
    static func label(_ day: Date, now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let d = calendar.startOfDay(for: day)
        if d == today { return "Hari ini" }
        if let y = calendar.date(byAdding: .day, value: -1, to: today), d == y { return "Kemarin" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: today) ? "d MMM" : "d MMM yyyy"
        return f.string(from: d)
    }

    /// id terbaru dulu: angka dibanding sebagai angka ("10" sebelum "9"), selain itu sebagai teks.
    static func idOrder(_ a: String, _ b: String) -> Bool {
        if let x = Int(a), let y = Int(b) { return x > y }
        return a.localizedStandardCompare(b) == .orderedDescending
    }
}
