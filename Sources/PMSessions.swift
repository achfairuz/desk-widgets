import Foundation
import Combine

// MARK: - Sesi PM & rute balasan
//
// Pengguna bisa menjalankan beberapa sesi PM (Claude Code) sekaligus, masing-masing di pane herdr/tmux sendiri.
// `deskctl hook / notify / reply / audit` mencatat pane asal (env HERDR_PANE_ID, atau TMUX_PANE) di data yang
// ditulisnya, dan `pm-sessions.json` berisi pane yang terakhir mengirim UserPromptSubmit/Notification/notify
// (terbaru dulu = sesi aktif). Aturan rute (sama dengan deskwidgets/core.py `route`):
// 1. Jawaban untuk sesuatu yang punya pane asal (popup hook, kabar PM, balasan dalam percakapan) → pane asal itu.
//    Pane asal sudah ditutup → teks jatuh ke sesi aktif (dengan catatan di UI); tombol (Enter/panah/Esc) tidak
//    pernah dialihkan ke sesi lain.
// 2. Prompt baru dari widget → sesi yang dipilih di widget, lalu sesi aktif, lalu terminal.target
//    (config `terminal.follow` = "fixed" menyematkan terminal.target).

struct PMSession: Equatable, Identifiable, Sendable {
    static func parseISO(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    var id: String { pane }
    let pane: String
    let backend: BackendKind
    var tab: String?
    var workspace: String?
    var at: Date?
    /// Nama singkat untuk UI: label tab herdr, selain itu id pane.
    var label: String { (tab?.isEmpty == false ? tab : nil) ?? pane }

    init(pane: String, backend: BackendKind, tab: String? = nil, workspace: String? = nil, at: Date? = nil) {
        self.pane = pane; self.backend = backend; self.tab = tab; self.workspace = workspace; self.at = at
    }

    init?(_ d: [String: Any]) {
        guard let pane = d["pane"] as? String, !pane.isEmpty,
              let b = (d["backend"] as? String).flatMap(BackendKind.init(rawValue:)), b == .herdr || b == .tmux else { return nil }
        self.init(pane: pane, backend: b, tab: (d["tab"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                  workspace: (d["workspace"] as? String).flatMap { $0.isEmpty ? nil : $0 }, at: Self.parseISO(d["at"] as? String))
    }
}

/// Pane yang mengajukan pertanyaan / mengirim kabar / menerima prompt awal.
struct PaneOrigin: Equatable, Sendable {
    let pane: String
    let backend: BackendKind
    var tab: String?
    var label: String { (tab?.isEmpty == false ? tab : nil) ?? pane }

    init(pane: String, backend: BackendKind = .herdr, tab: String? = nil) {
        self.pane = pane; self.backend = backend; self.tab = tab
    }

    /// Dari record JSON (event hook, pesan PM, riwayat prompt): "pane", "paneBackend", "tab".
    init?(_ d: [String: Any]) {
        guard let pane = d["pane"] as? String, !pane.isEmpty else { return nil }
        let b = (d["paneBackend"] as? String).flatMap(BackendKind.init(rawValue:)) ?? .herdr
        guard b == .herdr || b == .tmux else { return nil }
        self.init(pane: pane, backend: b, tab: (d["tab"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    init?(pane: String?, backend: String?, tab: String?) {
        guard let pane, !pane.isEmpty else { return nil }
        let b = backend.flatMap(BackendKind.init(rawValue:)) ?? .herdr
        guard b == .herdr || b == .tmux else { return nil }
        self.init(pane: pane, backend: b, tab: tab)
    }
}

struct PMRoute: @unchecked Sendable {
    enum Source: String, Sendable { case origin, picked, active, fixed, config }
    let backend: TerminalBackend
    let source: Source
    /// Pane tujuan (nil = terminal.target dari config).
    let pane: String?
    let paneBackend: BackendKind?
    let tab: String?
    /// Penjelasan kalau pane asal sudah tidak ada dan teks dialihkan.
    let note: String?
    /// Pane asal hilang (dipakai untuk menolak mengirim tombol ke sesi lain).
    var originGone: Bool = false

    /// "→ widget" / "→ herdr w1:p2" untuk UI.
    var shortLabel: String { tab.map { "→ \($0)" } ?? pane.map { "→ \($0)" } ?? "→ \(backend.label)" }
    var isSession: Bool { source != .config && source != .fixed }
}

enum PMRouter {
    static var sessionsURL: URL { AppPaths.support.appendingPathComponent("pm-sessions.json") }

    static func readSessions(_ url: URL = sessionsURL) -> [PMSession] {
        guard let data = try? Data(contentsOf: url),
              let arr = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["sessions"] as? [[String: Any]] else { return [] }
        return arr.compactMap(PMSession.init)
    }

    /// Backend untuk satu pane (herdr/tmux), memakai path & socket dari config.
    static func backend(_ kind: BackendKind, pane: String, _ c: ConfigValue) -> TerminalBackend {
        var v = c
        v.backend = kind
        v.target = pane
        return Backends.current(v)
    }

    /// true/false = pane ada / sudah hilang; nil = tidak bisa dicek (herdr/tmux tidak bisa dipanggil). Menjalankan proses:
    /// jangan dipanggil di main thread.
    nonisolated static func paneAlive(_ kind: BackendKind, _ pane: String, _ c: ConfigValue) -> Bool? {
        switch kind {
        case .herdr:
            guard FileManager.default.isExecutableFile(atPath: c.herdrPath) else { return nil }
            let r = ProcRunner.run(TermCommand(exe: c.herdrPath, args: ["pane", "get", pane], env: ["HERDR_SOCKET_PATH": c.herdrSocket]), timeout: 3)
            if r.status == 0 { return true }
            let msg = ProcRunner.errorMessage(r, tool: "herdr")
            return msg.contains("not_found") || msg.contains("not found") ? false : nil
        case .tmux:
            let r = ProcRunner.run(TermCommand(exe: c.tmuxPath, args: ["display-message", "-p", "-t", pane, "#{pane_id}"]), timeout: 3)
            if r.status == -1 || r.status == -2 { return nil }
            return r.status == 0
        case .terminal:
            return nil
        }
    }

    /// Pane herdr yang ada sekarang (satu panggilan `herdr pane list`); nil kalau herdr tidak bisa ditanya.
    nonisolated static func herdrPanes(_ c: ConfigValue) -> Set<String>? {
        guard FileManager.default.isExecutableFile(atPath: c.herdrPath) else { return nil }
        let r = ProcRunner.run(TermCommand(exe: c.herdrPath, args: ["pane", "list"], env: ["HERDR_SOCKET_PATH": c.herdrSocket]), timeout: 4)
        guard r.status == 0,
              let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any],
              let panes = (obj["result"] as? [String: Any])?["panes"] as? [[String: Any]] else { return nil }
        return Set(panes.compactMap { $0["pane_id"] as? String })
    }

    /// Ke mana teks dikirim. `alive` mengecek pane (nil = tidak diketahui → dianggap ada).
    /// `keysOnly`: jawaban berupa tombol (Enter/panah/Esc) — tidak pernah dialihkan ke sesi lain.
    static func resolve(_ c: ConfigValue, origin: PaneOrigin?, pick: String?, sessions: [PMSession],
                        keysOnly: Bool = false, alive: (BackendKind, String) -> Bool?) -> PMRoute {
        var note: String?
        if let o = origin {
            if alive(o.backend, o.pane) != false {
                return PMRoute(backend: backend(o.backend, pane: o.pane, c), source: .origin, pane: o.pane, paneBackend: o.backend,
                               tab: o.tab, note: nil)
            }
            note = "Pane asal \(o.tab.map { "\($0) (\(o.pane))" } ?? o.pane) sudah tidak ada"
            if keysOnly {
                return PMRoute(backend: backend(o.backend, pane: o.pane, c), source: .origin, pane: o.pane, paneBackend: o.backend,
                               tab: o.tab, note: note, originGone: true)
            }
        }
        var cands: [(PMRoute.Source, PMSession)] = []
        if let pick { cands += sessions.filter { $0.pane == pick }.map { (.picked, $0) } }
        if c.follow != .fixed || c.target.isEmpty { cands += sessions.filter { $0.pane != pick }.map { (.active, $0) } }
        for (src, s) in cands where alive(s.backend, s.pane) != false {
            return PMRoute(backend: backend(s.backend, pane: s.pane, c), source: src, pane: s.pane, paneBackend: s.backend,
                           tab: s.label, note: note.map { "\($0) — dikirim ke sesi aktif \(s.label)" }, originGone: note != nil)
        }
        return PMRoute(backend: Backends.current(c), source: c.follow == .fixed ? .fixed : .config, pane: nil, paneBackend: nil,
                       tab: nil, note: note.map { "\($0) — dikirim ke terminal.target \(c.target.isEmpty ? "(kosong)" : c.target)" },
                       originGone: note != nil)
    }
}

/// Daftar sesi PM (pm-sessions.json) untuk UI + pilihan sesi di widget Prompt.
@MainActor
final class PMSessionStore: ObservableObject {
    static let shared = PMSessionStore()

    /// Terbaru dulu (pertama = sesi aktif); pane yang sudah ditutup disaring.
    @Published private(set) var sessions: [PMSession] = []
    /// Sesi yang dipilih di widget Prompt (nil = ikuti sesi aktif). Disimpan di UserDefaults `prompt.session`.
    @Published var pick: String? {
        didSet { UserDefaults.standard.set(pick, forKey: "prompt.session") }
    }
    private var all: [PMSession] = []
    private var gone: Set<String> = []
    private var lastMod: Date?
    private var timer: Timer?
    private var tick = 0
    private var pruning = false
    /// Hanya uji: jangan memanggil herdr untuk menyaring pane yang hilang.
    var noPrune = false

    private init() {
        pick = UserDefaults.standard.string(forKey: "prompt.session")
    }

    func start() {
        guard timer == nil else { return }
        reload(force: true)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(force: false) }
        }
    }

    func reload(force: Bool) {
        tick += 1
        let mod = (try? FileManager.default.attributesOfItem(atPath: PMRouter.sessionsURL.path))?[.modificationDate] as? Date
        if force || mod != lastMod {
            lastMod = mod
            all = PMRouter.readSessions()
            apply()
            prune()
        } else if tick % 15 == 0 {
            prune()                                     // tiap ±30 dtk: pane yang ditutup hilang dari daftar
        }
    }

    private func apply() {
        let list = all.filter { !gone.contains($0.pane) }
        if list != sessions { sessions = list }
    }

    /// Cek di latar belakang pane mana yang sudah tidak ada (satu `herdr pane list`; tmux per pane).
    func prune() {
        guard !noPrune, !pruning, !all.isEmpty else { return }
        pruning = true
        let list = all, c = AppConfig.shared.value
        DispatchQueue.global(qos: .utility).async {
            var dead = Set<String>()
            let herdr = list.contains { $0.backend == .herdr } ? PMRouter.herdrPanes(c) : nil
            for s in list {
                switch s.backend {
                case .herdr: if let h = herdr, !h.contains(s.pane) { dead.insert(s.pane) }
                default: if PMRouter.paneAlive(s.backend, s.pane, c) == false { dead.insert(s.pane) }
                }
            }
            Task { @MainActor in
                self.pruning = false
                if dead != self.gone { self.gone = dead; self.apply() }
            }
        }
    }

    var active: PMSession? { sessions.first }
    /// Sesi yang dipilih masih ada? (kalau tidak, widget kembali mengikuti sesi aktif)
    var effectivePick: String? { pick.flatMap { p in sessions.contains { $0.pane == p } ? p : nil } }

    /// Rute untuk tampilan (tanpa memanggil herdr): ke mana prompt baru akan dikirim.
    func preview(_ c: ConfigValue = AppConfig.shared.value, origin: PaneOrigin? = nil) -> PMRoute {
        PMRouter.resolve(c, origin: origin, pick: effectivePick, sessions: sessions, alive: { _, _ in nil })
    }

    /// Rute sungguhan (cek pane hidup). Jalankan di latar belakang: memanggil herdr/tmux.
    nonisolated static func resolveLive(_ c: ConfigValue, origin: PaneOrigin?, pick: String?, sessions: [PMSession],
                                        keysOnly: Bool = false) -> PMRoute {
        PMRouter.resolve(c, origin: origin, pick: pick, sessions: sessions, keysOnly: keysOnly,
                         alive: { PMRouter.paneAlive($0, $1, c) })
    }
}

/// Kunci file yang sama dengan deskctl (`<data>/.deskctl.lock`, flock) untuk baca-ubah-tulis file data bersama.
enum DeskLock {
    static func with<T>(_ body: () -> T) -> T {
        let path = AppPaths.support.appendingPathComponent(".deskctl.lock").path
        let fd = open(path, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return body()
    }
}
