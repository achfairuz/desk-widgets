import Foundation
import Combine

// MARK: - Sesi PM & rute balasan
//
// Pengguna bisa menjalankan beberapa sesi PM (Claude Code) sekaligus, masing-masing di pane herdr/tmux sendiri.
// `deskctl hook / notify / reply / audit` mencatat pane asal (env HERDR_PANE_ID, atau TMUX_PANE) di data yang
// ditulisnya, dan `pm-sessions.json` berisi pane sesi PM (PMRules) yang terakhir mengirim UserPromptSubmit /
// Notification izin / notify (terbaru dulu = sesi aktif). Aturan rute (sama dengan deskwidgets/core.py `route`):
// 0. Teks yang membawa tugas (#id) dari widget mana pun → pane PEMILIK tugas (TaskOwners: sesi PM yang terakhir
//    menjalankan `deskctl audit …` untuk tugas itu) selama pane itu masih berisi sesi Claude; kalau tidak, aturan 1/2.
// 1. Jawaban untuk sesuatu yang punya pane asal (popup hook, kabar PM, balasan dalam percakapan) → pane asal itu.
//    Pane asal sudah ditutup → teks jatuh ke sesi aktif (dengan catatan di UI); tombol (Enter/panah/Esc) tidak
//    pernah dialihkan ke sesi lain.
// 2. Prompt baru dari widget → sesi yang dipilih di widget, lalu sesi aktif, lalu terminal.target
//    (config `terminal.follow` = "fixed" menyematkan terminal.target).
// 0b. Pemilik tugas tidak berisi Claude lagi → PM repo tugas itu (RepoPM: repos[].pm, sesi PM dengan cwd di
//    repos[].path atau di tab "pm" workspace repo, pane herdr "<ws>/pm") dengan catatan "dikirim ke PM stack (stack/pm)".
// 3. terminal.target berupa pane herdr/tmux yang sudah hilang → tidak pernah dikirim ke sana: sesi PM yang hidup,
//    lalu PM repo tugas / repo default, kalau tidak ada: rute `.none` (gagal dengan pesan jelas, tidak "terkirim").
//    Backend yang tidak bisa mengecek pane (Terminal/iTerm) tetap memakai terminal.target seperti biasa.

/// Sesi mana yang dihitung sebagai sesi PM (sama dengan deskwidgets/core.py `pm_rules` / `pm_session_ok`):
/// - `pm.workspaces` (default ["pm"], [] = semua): pane herdr di workspace lain (stack/app/bot, tempat agent
///   programmer/github) tidak pernah dihitung, apa pun cwd-nya. Pane yang diketahui berada di salah satu workspace itu
///   selalu dihitung (sesi PM sering `cd` ke repo / worktree).
/// - `"role": "pm"` (sesi dengan env DESKWIDGETS_ROLE=pm) dihitung.
/// - Hanya kalau workspace tidak diketahui (tmux, pm.workspaces []): `pm.cwd` (satu path atau daftar), dan cwd sesi harus SAMA PERSIS (bukan subfolder: semua worktree ada di bawah
///   folder home). Tanpa pm.cwd: entri yang sudah tercatat tetap dihitung.
struct PMRules: Equatable, Sendable {
    var cwds: [String] = []
    var workspaces: [String] = ["pm"]
    /// `pm.tabs` (bawaan ["pm"]): pane herdr di tab berlabel ini (atau pane berlabel "<ws>/pm") = sesi PM workspace
    /// repo itu (stack/pm, app/pm…), walau workspace-nya tidak ada di pm.workspaces. Tab lain (prog-1, github) tidak.
    var tabs: [String] = ["pm"]

    static let defaultWorkspaces = ["pm"]
    static let defaultTabs = ["pm"]

    /// Path dinormalisasi: ~ diperluas, symlink diikuti (/tmp → /private/tmp), tanpa garis miring di akhir.
    static func real(_ p: String) -> String {
        let e = (p as NSString).expandingTildeInPath
        if let r = realpath(e, nil) { defer { free(r) }; return String(cString: r) }
        return URL(fileURLWithPath: e).standardizedFileURL.path
    }

    private static func list(_ v: Any?) -> [String]? {
        if let s = v as? String { return [s] }
        guard let a = v as? [Any] else { return nil }
        return a.compactMap { $0 as? String }
    }

    init(cwds: [String] = [], workspaces: [String] = PMRules.defaultWorkspaces, tabs: [String] = PMRules.defaultTabs) {
        self.cwds = cwds.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map(Self.real)
        self.workspaces = workspaces.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        self.tabs = tabs.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    /// Dari objek `pm` di config.json.
    init(pm: [String: Any]?) {
        self.init(cwds: Self.list(pm?["cwd"]) ?? [], workspaces: Self.list(pm?["workspaces"]) ?? Self.defaultWorkspaces,
                  tabs: Self.list(pm?["tabs"]) ?? Self.defaultTabs)
    }

    /// Tab PM workspace repo (sama dengan core.py `pm_tab_ok`): label tab ada di `tabs`, atau label pane "<ws>/pm".
    func tabOK(_ tab: String?, paneLabel: String? = nil) -> Bool {
        if let t = tab?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty, tabs.contains(t) { return true }
        guard let pl = paneLabel?.trimmingCharacters(in: .whitespaces).lowercased(), let i = pl.lastIndex(of: "/") else { return false }
        return tabs.contains(String(pl[pl.index(after: i)...]))
    }

    static var current: PMRules { PMRules(pm: AppConfig.shared.raw()["pm"] as? [String: Any]) }

    func workspaceOK(_ name: String?) -> Bool {
        guard let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty, !workspaces.isEmpty else { return true }
        return workspaces.contains(n.lowercased())
    }

    func workspaceListed(_ name: String?) -> Bool {
        guard let n = name?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return false }
        return workspaces.contains(n.lowercased())
    }

    /// Entri pm-sessions.json / event hook (kunci "workspace", "role", "cwd") masih sesi PM?
    func accepts(_ d: [String: Any]) -> Bool {
        if (d["backend"] as? String ?? "herdr") == "herdr", (d["workspace"] as? String)?.isEmpty == false,
           tabOK(d["tab"] as? String) { return true }          // tab "pm" workspace repo (stack/pm)
        guard workspaceOK(d["workspace"] as? String) else { return false }
        if d["role"] as? String == "pm" || workspaceListed(d["workspace"] as? String) { return true }
        guard !cwds.isEmpty else { return true }
        guard let cwd = d["cwd"] as? String, !cwd.isEmpty else { return false }
        return cwds.contains(Self.real(cwd))
    }
}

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
    var cwd: String?
    /// Nama singkat untuk UI: label tab herdr, selain itu id pane.
    var label: String { (tab?.isEmpty == false ? tab : nil) ?? pane }

    init(pane: String, backend: BackendKind, tab: String? = nil, workspace: String? = nil, at: Date? = nil, cwd: String? = nil) {
        self.pane = pane; self.backend = backend; self.tab = tab; self.workspace = workspace; self.at = at; self.cwd = cwd
    }

    init?(_ d: [String: Any]) {
        guard let pane = d["pane"] as? String, !pane.isEmpty,
              let b = (d["backend"] as? String).flatMap(BackendKind.init(rawValue:)), b == .herdr || b == .tmux else { return nil }
        self.init(pane: pane, backend: b, tab: (d["tab"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                  workspace: (d["workspace"] as? String).flatMap { $0.isEmpty ? nil : $0 }, at: Self.parseISO(d["at"] as? String),
                  cwd: (d["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 })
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

/// Pemilik tugas (sama dengan deskwidgets/core.py `task_owner`): field "owner" di audit.json / tasks-<profil>.json;
/// tugas yang ditulis sebelum field itu ada: entri history terbaru yang membawa pane.
enum TaskOwners {
    static func owner(_ item: [String: Any]) -> PaneOrigin? {
        if let o = (item["owner"] as? [String: Any]).flatMap(PaneOrigin.init) { return o }
        for h in ((item["history"] as? [[String: Any]]) ?? []).reversed() {
            if let o = PaneOrigin(h) { return o }
        }
        return nil
    }

    static func parse(_ data: Data) -> [String: PaneOrigin] { parseAll(data).owners }

    /// Pemilik + petunjuk repo (RepoPM.hints) per id tugas.
    static func parseAll(_ data: Data) -> (owners: [String: PaneOrigin], repos: [String: [String]]) {
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        var out: [String: PaneOrigin] = [:], repos: [String: [String]] = [:]
        for it in items {
            guard let id = (it["id"] as? String) ?? (it["id"] as? NSNumber)?.stringValue else { continue }
            if let o = owner(it) { out[id] = o }
            let h = RepoPM.hints(it)
            if !h.isEmpty { repos[id] = h }
        }
        return (out, repos)
    }

    @MainActor private static var cache: (url: URL, mod: Date?, owners: [String: PaneOrigin], repos: [String: [String]])?

    @MainActor private static func load(_ url: URL?) {
        let u = url ?? AuditStore.fileURL(for: ProfileState.shared.kind)
        let mod = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
        if cache == nil || cache?.url != u || cache?.mod != mod {
            let p: (owners: [String: PaneOrigin], repos: [String: [String]]) = (try? Data(contentsOf: u)).map(parseAll) ?? ([:], [:])
            cache = (u, mod, p.owners, p.repos)
        }
    }

    /// Pemilik tugas `item` di daftar tugas profil aktif; nil = tanpa tugas / tugas tanpa pemilik.
    @MainActor static func owner(item: String?, url: URL? = nil) -> PaneOrigin? {
        guard let item, !item.isEmpty else { return nil }
        load(url)
        return cache?.owners[item]
    }

    /// Repo tugas `item` (RepoPM.repo); nil = tidak diketahui.
    @MainActor static func repo(item: String?, _ c: ConfigValue, url: URL? = nil) -> RepoRef? {
        guard let item, !item.isEmpty else { return nil }
        load(url)
        return RepoPM.repo(hints: cache?.repos[item] ?? [], c)
    }
}

/// PM per repo (sama dengan core.py `task_repo` / `repo_pm_candidates`): satu sesi PM per repo. herdr: tab "pm" di
/// workspace repo (pane "stack/pm"); backend lain: `repos[].pm` (pane tmux, mis. "pm:0.1") atau sesi PM tercatat
/// dengan cwd di `repos[].path`.
enum RepoPM {
    static let ref = try! NSRegularExpression(pattern: #"(?<![\w/])(?:([A-Za-z][\w.-]*(?:/[\w.-]+)?)#|#)(\d{1,7})\b"#)

    /// Petunjuk repo sebuah tugas, urut: field "repo" ("=<nama>"), lalu awalan referensi PR di "pr" / teks tugas
    /// ("stack" untuk "stack#760", "" untuk "#760" = repo default).
    static func hints(_ it: [String: Any]) -> [String] {
        var out: [String] = []
        if let r = it["repo"] as? String, !r.isEmpty {
            out.append("=" + (r.split(separator: "#").first.map(String.init) ?? r).trimmingCharacters(in: .whitespaces))
        }
        for f in ["pr", "task", "title"] {
            let vs: [String] = (it[f] as? [Any])?.compactMap { $0 as? String } ?? [(it[f] as? String) ?? ""]
            for v in vs {
                let ns = v as NSString
                for m in ref.matches(in: v, range: NSRange(location: 0, length: ns.length)) {
                    out.append(m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1)))
                }
            }
        }
        return out
    }

    static func repo(hints: [String], _ c: ConfigValue) -> RepoRef? {
        for h in hints {
            if h.hasPrefix("=") { if let r = c.repo(String(h.dropFirst())) { return r }; continue }
            if let r = c.repo(h.isEmpty ? c.defaultRepo : h) { return r }
        }
        return nil
    }

    static func repo(of item: [String: Any], _ c: ConfigValue) -> RepoRef? { repo(hints: hints(item), c) }

    /// Pane yang mungkin berisi PM repo `r`, terbaik dulu. `herdrPMs`: workspace (huruf kecil) → pane tab PM yang
    /// berisi Claude (PMRouter.herdrPMs).
    static func candidates(_ r: RepoRef, _ c: ConfigValue, sessions: [PMSession], herdrPMs: [String: PaneOrigin]?,
                           rules: PMRules) -> [PaneOrigin] {
        var out: [PaneOrigin] = []
        if !r.pm.isEmpty, c.backend == .herdr || c.backend == .tmux { out.append(PaneOrigin(pane: r.pm, backend: c.backend)) }
        for s in sessions {
            let inPath = !r.path.isEmpty && s.cwd.map { cwd in
                let x = PMRules.real(cwd); return x == r.path || x.hasPrefix(r.path + "/")
            } == true
            let inWS = s.workspace?.lowercased() == r.pmWorkspace && rules.tabOK(s.tab)
            if inPath || inWS { out.append(PaneOrigin(pane: s.pane, backend: s.backend, tab: s.label)) }
        }
        if let h = herdrPMs?[r.pmWorkspace] { out.append(h) }
        var seen = Set<String>()
        return out.filter { seen.insert("\($0.backend.rawValue) \($0.pane)").inserted }
    }
}

/// Rute tanpa tujuan (terminal.target mati, tidak ada sesi PM hidup): setiap kirim gagal dengan alasannya.
struct NoRouteBackend: TerminalBackend {
    let kind: BackendKind
    let error: String
    var target: String { "" }
    var canRead: Bool { false }
    var canSendKeys: Bool { false }
    var label: String { "tanpa sesi PM" }
    func problem() -> String? { error }
    func sendCommands(_ text: String) -> [TermCommand] { [] }
    func keyCommands(_ keys: [TermKey]) -> [TermCommand] { [] }
    func literalCommands(_ text: String) -> [TermCommand] { [] }
    func readCommand(_ mode: ReadMode) -> TermCommand? { nil }
    func focusCommands() -> [TermCommand] { [] }
    func status() -> Result<String, BackendError> { .failure(BackendError(message: error)) }
}

struct PMRoute: @unchecked Sendable {
    enum Source: String, Sendable { case owner, repo, origin, picked, active, fixed, config, none }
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
    var isSession: Bool { source != .config && source != .fixed && source != .none }
}

enum PMRouter {
    static var sessionsURL: URL { AppPaths.support.appendingPathComponent("pm-sessions.json") }

    /// Sesi PM, terbaru dulu. Entri yang melanggar aturan sesi PM (pane agent, workspace lain, cwd yang bukan persis
    /// pm.cwd) dibuang saat dibaca (PMRules).
    static func readSessions(_ url: URL = sessionsURL, rules: PMRules? = nil) -> [PMSession] {
        guard let data = try? Data(contentsOf: url),
              let arr = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["sessions"] as? [[String: Any]] else { return [] }
        let r = rules ?? PMRules.current
        return arr.filter(r.accepts).compactMap(PMSession.init)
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

    /// true/false = pane berisi / tidak berisi sesi Claude; nil = tidak bisa dicek. Sama dengan core.py `pane_claude`
    /// (tmux: nama proses Claude Code = nomor versinya, jadi apa pun selain shell dihitung). Menjalankan proses.
    nonisolated static func paneClaude(_ kind: BackendKind, _ pane: String, _ c: ConfigValue) -> Bool? {
        switch kind {
        case .herdr:
            guard FileManager.default.isExecutableFile(atPath: c.herdrPath) else { return nil }
            let r = ProcRunner.run(TermCommand(exe: c.herdrPath, args: ["pane", "get", pane], env: ["HERDR_SOCKET_PATH": c.herdrSocket]), timeout: 3)
            if r.status == 0 {
                let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any]
                guard let info = (obj?["result"] as? [String: Any])?["pane"] as? [String: Any] else { return nil }
                return info["agent"] as? String == "claude"
            }
            let msg = ProcRunner.errorMessage(r, tool: "herdr")
            return msg.contains("not_found") || msg.contains("not found") ? false : nil
        case .tmux:
            let r = ProcRunner.run(TermCommand(exe: c.tmuxPath, args: ["display-message", "-p", "-t", pane, "#{pane_id} #{pane_current_command}"]), timeout: 3)
            if r.status == -1 || r.status == -2 { return nil }
            let parts = r.stdout.split(whereSeparator: \.isWhitespace)
            guard r.status == 0, parts.count >= 2 else { return false }
            let cmd = parts[1].drop { $0 == "-" }.lowercased()
            return !["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "pwsh", "powershell", "cmd", "login"].contains(cmd)
        case .terminal:
            return nil
        }
    }

    /// Pane herdr yang ada sekarang → agen di dalamnya ("" = shell biasa), dari satu `herdr pane list`;
    /// nil kalau herdr tidak bisa ditanya.
    nonisolated static func herdrPanes(_ c: ConfigValue) -> [String: String]? {
        guard FileManager.default.isExecutableFile(atPath: c.herdrPath) else { return nil }
        let r = ProcRunner.run(TermCommand(exe: c.herdrPath, args: ["pane", "list"], env: ["HERDR_SOCKET_PATH": c.herdrSocket]), timeout: 4)
        guard r.status == 0,
              let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any],
              let panes = (obj["result"] as? [String: Any])?["panes"] as? [[String: Any]] else { return nil }
        return Dictionary(panes.compactMap { p in (p["pane_id"] as? String).map { ($0, p["agent"] as? String ?? "") } },
                          uniquingKeysWith: { a, _ in a })
    }

    /// Pane tab PM per workspace herdr (huruf kecil): tab berlabel `rules.tabs` atau pane "<ws>/pm" yang berisi Claude.
    /// nil kalau herdr tidak bisa ditanya. Menjalankan proses (3 panggilan herdr).
    nonisolated static func herdrPMs(_ c: ConfigValue, rules: PMRules) -> [String: PaneOrigin]? {
        guard FileManager.default.isExecutableFile(atPath: c.herdrPath) else { return nil }
        func list(_ what: String) -> [[String: Any]]? {
            let r = ProcRunner.run(TermCommand(exe: c.herdrPath, args: [what, "list"], env: ["HERDR_SOCKET_PATH": c.herdrSocket]), timeout: 4)
            guard r.status == 0, let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any] else { return nil }
            return (obj["result"] as? [String: Any])?[what + "s"] as? [[String: Any]]
        }
        guard let panes = list("pane") else { return nil }
        let tabs = Dictionary((list("tab") ?? []).compactMap { t in (t["tab_id"] as? String).map { ($0, t["label"] as? String ?? "") } },
                              uniquingKeysWith: { a, _ in a })
        let wss = Dictionary((list("workspace") ?? []).compactMap { w in (w["workspace_id"] as? String).map { ($0, (w["label"] as? String ?? "").lowercased()) } },
                             uniquingKeysWith: { a, _ in a })
        return pmPanes(panes, tabs: tabs, workspaces: wss, rules: rules)
    }

    /// Bagian murni herdrPMs (untuk uji): baris `herdr pane list` + label tab/workspace → workspace → pane PM.
    static func pmPanes(_ panes: [[String: Any]], tabs: [String: String], workspaces: [String: String], rules: PMRules) -> [String: PaneOrigin] {
        var out: [String: PaneOrigin] = [:]
        for p in panes.sorted(by: { ($0["pane_id"] as? String ?? "") < ($1["pane_id"] as? String ?? "") }) {
            guard let id = p["pane_id"] as? String, p["agent"] as? String == "claude" else { continue }
            let tid = p["tab_id"] as? String ?? "", label = p["label"] as? String
            let wid = p["workspace_id"] as? String ?? String(id.split(separator: ":").first ?? "")
            guard let ws = workspaces[wid], !ws.isEmpty, out[ws] == nil, rules.tabOK(tabs[tid], paneLabel: label) else { continue }
            out[ws] = PaneOrigin(pane: id, backend: .herdr, tab: (label?.isEmpty == false ? label : nil) ?? tabs[tid])
        }
        return out
    }

    /// Ke mana teks dikirim. `alive` mengecek pane (nil = tidak diketahui → dianggap ada).
    /// `keysOnly`: jawaban berupa tombol (Enter/panah/Esc) — tidak pernah dialihkan ke sesi lain.
    /// `owner` (teks tentang sebuah tugas) menang atas `origin` dan `pick` selama pane-nya masih berisi sesi Claude
    /// (`claude`); kalau tidak, aturan biasa + catatan.
    /// `repo` (repo tugas): kalau pemilik sudah tidak berisi Claude, teks ke PM repo itu (RepoPM.candidates, dengan
    /// `herdrPMs` = PMRouter.herdrPMs). terminal.target herdr/tmux yang mati tidak pernah dipakai (lihat aturan 3).
    static func resolve(_ c: ConfigValue, origin: PaneOrigin?, pick: String?, sessions: [PMSession],
                        keysOnly: Bool = false, owner: PaneOrigin? = nil, repo: RepoRef? = nil,
                        herdrPMs: [String: PaneOrigin]? = nil, rules: PMRules = PMRules(),
                        claude: (BackendKind, String) -> Bool? = { _, _ in nil },
                        alive: (BackendKind, String) -> Bool?) -> PMRoute {
        var note: String?
        var origin = origin
        var gone: String?
        func findPM(_ r: RepoRef?, skip: String? = nil) -> PaneOrigin? {
            guard let r else { return nil }
            return RepoPM.candidates(r, c, sessions: sessions, herdrPMs: herdrPMs, rules: rules)
                .first { $0.pane != skip && claude($0.backend, $0.pane) != false }
        }
        func pmName(_ r: RepoRef, _ x: PaneOrigin) -> String { "PM \(r.label) (\(x.label))" }
        if let w = owner, !keysOnly {
            if claude(w.backend, w.pane) != false {
                return PMRoute(backend: backend(w.backend, pane: w.pane, c), source: .owner, pane: w.pane, paneBackend: w.backend,
                               tab: sessions.first { $0.pane == w.pane }?.tab ?? w.tab, note: nil)
            }
            gone = "Tab pemilik tugas \(w.tab.map { "\($0) (\(w.pane))" } ?? w.pane) sudah tidak berisi sesi Claude"
            if origin?.pane == w.pane { origin = nil }
            if let r = repo, let x = findPM(r, skip: w.pane) {
                return PMRoute(backend: backend(x.backend, pane: x.pane, c), source: .repo, pane: x.pane, paneBackend: x.backend,
                               tab: x.tab, note: "\(gone!) — dikirim ke \(pmName(r, x))")
            }
        }
        if let o = origin {
            if alive(o.backend, o.pane) != false {
                return PMRoute(backend: backend(o.backend, pane: o.pane, c), source: .origin, pane: o.pane, paneBackend: o.backend,
                               tab: o.tab, note: gone.map { "\($0) — dikirim ke \(o.label)" })
            }
            note = "Pane asal \(o.tab.map { "\($0) (\(o.pane))" } ?? o.pane) sudah tidak ada"
            if keysOnly {
                return PMRoute(backend: backend(o.backend, pane: o.pane, c), source: .origin, pane: o.pane, paneBackend: o.backend,
                               tab: o.tab, note: note, originGone: true)
            }
        }
        if let gone { note = note.map { "\(gone); \($0)" } ?? gone }
        var cands: [(PMRoute.Source, PMSession)] = []
        if let pick { cands += sessions.filter { $0.pane == pick }.map { (.picked, $0) } }
        if c.follow != .fixed || c.target.isEmpty { cands += sessions.filter { $0.pane != pick }.map { (.active, $0) } }
        for (src, s) in cands where alive(s.backend, s.pane) != false {
            return PMRoute(backend: backend(s.backend, pane: s.pane, c), source: src, pane: s.pane, paneBackend: s.backend,
                           tab: s.label, note: note.map { "\($0) — dikirim ke sesi aktif \(s.label)" }, originGone: note != nil)
        }
        if c.backend == .herdr || c.backend == .tmux, !c.target.isEmpty, alive(c.backend, c.target) == false {
            // terminal.target sudah hilang: jangan pernah kirim ke sana.
            let why = [note, "terminal.target \(c.target) sudah tidak ada"].compactMap { $0 }.joined(separator: "; ")
            let tried = Set(cands.map { $0.1.pane })
            for s in sessions where !tried.contains(s.pane) && alive(s.backend, s.pane) != false {
                return PMRoute(backend: backend(s.backend, pane: s.pane, c), source: .active, pane: s.pane, paneBackend: s.backend,
                               tab: s.label, note: "\(why) — dikirim ke sesi PM \(s.label)", originGone: note != nil)
            }
            let r = repo ?? c.repo(c.defaultRepo)
            if let r, let x = findPM(r) {
                return PMRoute(backend: backend(x.backend, pane: x.pane, c), source: .repo, pane: x.pane, paneBackend: x.backend,
                               tab: x.tab, note: "\(why) — dikirim ke \(pmName(r, x))", originGone: note != nil)
            }
            let err = "Tidak ada sesi PM yang hidup\(r.map { " untuk repo \($0.label)" } ?? "") (\(why)); pilih sesi di widget atau atur terminal.target"
            return PMRoute(backend: NoRouteBackend(kind: c.backend, error: err), source: .none, pane: nil, paneBackend: nil,
                           tab: nil, note: nil, originGone: note != nil)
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
    /// Pane herdr → agen, dari pengecekan terakhir (nil = belum diketahui); untuk pratinjau "→ tab".
    @Published private(set) var paneAgents: [String: String]?
    /// Workspace herdr → pane tab PM berisi Claude (PMRouter.herdrPMs), dari pengecekan terakhir.
    @Published private(set) var herdrPMs: [String: PaneOrigin]?
    /// terminal.target (herdr/tmux) masih ada? Dari `pane get` (sama dengan pengiriman sungguhan: herdr juga menerima
    /// nama agent / id lama sebagai target, yang tidak muncul di `pane list`). nil = belum / tidak bisa dicek.
    @Published private(set) var targetAlive: (target: String, alive: Bool?)?
    /// Sesi lain yang dipilih pengguna untuk SATU tugas (mengalahkan pemiliknya sekali ini; tidak disimpan).
    @Published var itemPick: (item: String, pane: String)?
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
        guard !noPrune, !pruning else { return }
        pruning = true
        let list = all, c = AppConfig.shared.value, rules = PMRules.current
        DispatchQueue.global(qos: .utility).async {
            var dead = Set<String>()
            let herdr = PMRouter.herdrPanes(c)
            let pms = herdr == nil ? nil : PMRouter.herdrPMs(c, rules: rules)
            let tAlive: Bool? = (c.backend == .herdr || c.backend == .tmux) && !c.target.isEmpty
                ? PMRouter.paneAlive(c.backend, c.target, c) : nil
            for s in list {
                switch s.backend {
                case .herdr: if let h = herdr, h[s.pane] == nil { dead.insert(s.pane) }
                default: if PMRouter.paneAlive(s.backend, s.pane, c) == false { dead.insert(s.pane) }
                }
            }
            Task { @MainActor in
                self.pruning = false
                if herdr != self.paneAgents { self.paneAgents = herdr }
                if pms != self.herdrPMs { self.herdrPMs = pms }
                if self.targetAlive?.target != c.target || self.targetAlive?.alive != tAlive { self.targetAlive = (c.target, tAlive) }
                if dead != self.gone { self.gone = dead; self.apply() }
            }
        }
    }

    var active: PMSession? { sessions.first }
    /// Sesi yang dipilih masih ada? (kalau tidak, widget kembali mengikuti sesi aktif)
    var effectivePick: String? { pick.flatMap { p in sessions.contains { $0.pane == p } ? p : nil } }

    /// Pemilik dan pilihan yang berlaku untuk teks tentang `item`. `editor`: dari widget Prompt (pilihan sesi untuk
    /// tugas itu berlaku; balasan di popup selalu mengikuti pemilik).
    func target(item: String?, editor: Bool = true) -> (owner: PaneOrigin?, pick: String?, repo: RepoRef?) {
        let repo = TaskOwners.repo(item: item, AppConfig.shared.value)
        if editor, let o = itemPick, o.item == item, sessions.contains(where: { $0.pane == o.pane }) { return (nil, o.pane, repo) }
        return (TaskOwners.owner(item: item), effectivePick, repo)
    }

    /// Rute untuk tampilan (tanpa memanggil herdr): ke mana pesan akan dikirim.
    func preview(_ c: ConfigValue = AppConfig.shared.value, origin: PaneOrigin? = nil, item: String? = nil,
                 editor: Bool = true) -> PMRoute {
        let t = target(item: item, editor: editor), agents = paneAgents
        let tAlive = targetAlive.flatMap { $0.target == c.target ? $0.alive : nil }
        return PMRouter.resolve(c, origin: origin, pick: t.pick, sessions: sessions, owner: t.owner, repo: t.repo,
                                herdrPMs: herdrPMs, rules: PMRules.current,
                                claude: { b, p in b == .herdr ? agents.map { $0[p] == "claude" } : nil },
                                alive: { b, p in
                                    if b == c.backend, p == c.target { return tAlive }   // lihat targetAlive
                                    return b == .herdr ? agents.map { $0[p] != nil } : nil
                                })
    }

    /// Rute sungguhan (cek pane hidup). Jalankan di latar belakang: memanggil herdr/tmux.
    nonisolated static func resolveLive(_ c: ConfigValue, origin: PaneOrigin?, pick: String?, sessions: [PMSession],
                                        keysOnly: Bool = false, owner: PaneOrigin? = nil, repo: RepoRef? = nil,
                                        rules: PMRules = PMRules()) -> PMRoute {
        // Pane tab PM herdr (tanpa herdr terpasang: nil, backend lain tidak terpengaruh).
        let pms = owner != nil || c.backend == .herdr ? PMRouter.herdrPMs(c, rules: rules) : nil
        return PMRouter.resolve(c, origin: origin, pick: pick, sessions: sessions, keysOnly: keysOnly, owner: owner, repo: repo,
                                herdrPMs: pms, rules: rules,
                                claude: { PMRouter.paneClaude($0, $1, c) }, alive: { PMRouter.paneAlive($0, $1, c) })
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
