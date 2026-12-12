import Foundation

// MARK: - config.json (per pengguna)
//
// AppPaths.support/config.json. Skema (semua kunci opsional kecuali yang dipakai):
// {
//   "version": 2,
//   "org": "<owner default>", "default": "<repo default>",
//   "repos": [{"owner": "<org>", "name": "<repo>", "label": "<chip>"}],
//   "terminal": {"backend": "herdr|tmux|terminal", "target": "…", "app": "Terminal|iTerm2",
//                "herdrPath": "…", "herdrSocket": "…", "tmuxPath": "…", "follow": "active|fixed"},
//   "widgets": {"enabled": ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"],
//               "byProfile": {"marketing": ["audit", "calendar", "schedule", "timer", "notes", "links", "kpi"],
//                             "design": ["audit", "timer", "notes", "palette", "moodboard"]}},
//     (enabled = profil developer; byProfile.<nama> = profil lain, default per profil di ProfileKind.defaultWidgets)
//     "disabled": ["island", "ideas"]   (widget yang default NYALA di semua profil — WidgetID.defaultOn: Dynamic
//                               Island, Rencana Ide — dimatikan di sini;
//                               juga widget alat profil: devtools / designtools / channels, WidgetID.profileTools)
//   "profile": {"name": "developer|marketing|design"},   (default developer; lihat Profile.swift)
//   "moodboard": {"dir": "/folder/gambar"},
//   "prompt": {"prefix": "[Widget Audit #{item}]", "templates": [{"label": "…", "text": "…"}]},
//   "pm": {"cwd": ["/path/proyek/pm"], "acceptAllSessions": false},
//   "calendar": {"name": "Audit UI"},
//   "emulator": {"adbPath": "", "device": "", "avd": ""},
//   "theme": {"name": "pastel|anime|comic", "wallpaperDir": ""}
//     (name juga dipakai web UI, yang punya auto/light/dark; nilai yang bukan tema app ini diabaikan)
// }
// Config lama (tanpa "version": hanya org/default/repos) tetap dibaca. Pada instalasi lama, backend = herdr,
// target dari UserDefaults `prompt.target`, dan widget aktif = semua kecuali yang dimatikan lewat `off.<id>`.
// Instalasi baru (config.json belum ada) mendapat default netral. Dipakai juga oleh `deskctl config …`.

struct RepoRef: Equatable, Sendable {
    let owner: String
    let name: String
    let label: String
    /// Sesi PM repo ini (opsional, lihat PMSessions.swift RepoPM): `pm` = pane/target PM-nya (herdr/tmux),
    /// `path` = folder lokal repo (sesi PM dengan cwd di dalamnya), `workspace` = workspace herdr (bawaan: label).
    var pm: String = ""
    var path: String = ""
    var workspace: String = ""
    /// `repos[].keywords` (daftar atau teks dipisah koma, opsional): kata yang menandai ide milik repo ini
    /// (IdeasWidget.swift Ideas.matchRepo, sama dengan core.py idea_repo_match).
    var keywords: [String] = []
    var full: String { "\(owner)/\(name)" }
    var pmWorkspace: String { (workspace.isEmpty ? label : workspace).lowercased() }
}

struct PromptTemplate: Equatable, Sendable {
    let label: String
    let text: String
}

enum WidgetID {
    /// Widget berjendela (urutan = urutan menu) + pmDialog (popup, tanpa jendela).
    static let all = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"]
    /// Widget yang tidak terhubung ke PM/AI (profil Marketing dan Desain).
    static let extra = ["links", "kpi", "palette", "moodboard"]
    /// Widget yang default NYALA di semua profil, config lama maupun baru (Dynamic Island). Dimatikan lewat
    /// `widgets.disabled`, bukan `widgets.enabled` (daftar lama tidak mengenalnya, dan UI web menulis ulang daftar itu).
    /// Rencana Ide (`ideas`, IdeasWidget.swift) adalah widget berjendela di semua profil, jadi juga ada di `available`.
    static let defaultOn = ["island", "ideas"]
    /// Widget umum yang dipakai semua profil.
    static let common = ["audit", "calendar", "schedule", "timer", "notes"]
    /// Widget alat per profil (ProfileTools.swift): default NYALA di profilnya saja, dimatikan lewat
    /// `widgets.disabled` seperti Dynamic Island; tidak pernah ditulis ke `widgets.enabled` / `byProfile`.
    static let profileTools = ["devtools", "designtools", "channels"]
    static let titles: [String: String] = [
        "audit": "Audit", "calendar": "Kalender", "schedule": "Jadwal", "timer": "Timer", "notes": "Catatan",
        "prompt": "Prompt PM", "pmDialog": "Popup izin PM", "herdr": "herdr", "emulator": "Emulator Android",
        "links": "Tautan Cepat", "kpi": "Target/KPI", "palette": "Palet Warna", "moodboard": "Moodboard",
        "island": "Dynamic Island", "ideas": "Rencana Ide",
        "devtools": "Alat Dev", "designtools": "Alat Desain", "channels": "Kanal Marketing",
    ]
    /// Judul di menu: di luar profil developer widget tugas bernama netral "Tugas".
    static func title(_ id: String, _ profile: ProfileKind) -> String {
        id == "audit" && !profile.isDeveloper ? "Tugas" : (titles[id] ?? id)
    }
    /// Nama lama / alias → id.
    static func normalize(_ s: String) -> String {
        switch s.lowercased() {
        case "timeline", "jadwal", "schedule": return "schedule"
        case "pmdialog", "pm-dialog", "dialog": return "pmDialog"
        case "kalender", "calendar": return "calendar"
        case "catatan", "notes": return "notes"
        case "tugas", "tasks", "audit": return "audit"
        case "tautan", "link", "links": return "links"
        case "target", "kpi": return "kpi"
        case "palet", "palette": return "palette"
        case "moodboard": return "moodboard"
        case "island", "dynamic-island", "dynamicisland", "dynamic_island": return "island"
        case "ideas", "ide", "idea", "rencana-ide", "rencanaide", "rencana": return "ideas"
        case "devtools", "dev-tools", "alat-dev": return "devtools"
        case "designtools", "design-tools", "alat-desain", "alatdesain": return "designtools"
        case "channels", "kanal", "kanal-marketing", "marketing-channels": return "channels"
        default: return s
        }
    }
    /// Id jendela di Layouts (Jadwal = "timeline").
    static func windowID(_ id: String) -> String { id == "schedule" ? "timeline" : id }
    static func configID(_ windowID: String) -> String { windowID == "timeline" ? "schedule" : windowID }
}

enum BackendKind: String, Sendable, CaseIterable {
    case herdr, tmux, terminal
}

enum TerminalFollow: String, Sendable { case active, fixed }

struct ConfigValue: Equatable, Sendable {
    var org: String
    var repos: [RepoRef]
    var defaultRepo: String
    var backend: BackendKind
    var target: String
    var terminalApp: String          // Terminal | iTerm2 (backend terminal; tmux: app yang diaktifkan saat "Buka terminal")
    var herdrPath: String
    var herdrSocket: String
    var tmuxPath: String
    /// `terminal.follow`: active (bawaan) = widget Prompt mengirim ke sesi PM yang terakhir dipakai (pm-sessions.json),
    /// terminal.target hanya cadangan; fixed = selalu terminal.target. Jawaban popup/kabar tetap ke pane asalnya.
    var follow: TerminalFollow = .active
    /// Widget aktif untuk profil yang sedang dipakai (developer: widgets.enabled; lainnya: widgets.byProfile.<nama>).
    var enabledWidgets: [String]
    /// `widgets.disabled`: widget default-nyala (WidgetID.defaultOn) yang dimatikan, berlaku di semua profil.
    var disabledWidgets: [String] = []
    var profile: ProfileKind = .developer
    var moodboardDir: String? = nil
    var promptPrefix: String
    var templates: [PromptTemplate]
    var calendarName: String
    var adbPath: String
    var emulatorDevice: String
    var emulatorAVD: String
    var wallpaperDir: String?
    var themeName: String?           // theme.name mentah (pastel/anime/comic dipakai; lainnya diabaikan)
    var legacy: Bool

    func isEnabled(_ id: String) -> Bool {
        let c = WidgetID.normalize(id)
        if WidgetID.defaultOn.contains(c) { return !disabledWidgets.contains(c) }
        guard profile.available.contains(c) else { return false }   // mis. Prompt/herdr/emulator di luar profil developer
        if WidgetID.profileTools.contains(c) { return !disabledWidgets.contains(c) }   // alat profil: default nyala
        if c == "herdr" && backend != .herdr { return false }
        return enabledWidgets.contains(c)
    }

    /// Repo dari label / nama / "owner/nama" (tanpa beda huruf besar-kecil).
    func repo(_ s: String) -> RepoRef? {
        let l = s.lowercased()
        if l.contains("/") { return repos.first { $0.full.lowercased() == l } }
        return repos.first { $0.label.lowercased() == l } ?? repos.first { $0.name.lowercased() == l }
    }
}

final class AppConfig: @unchecked Sendable {
    static let shared = AppConfig()

    static let defaultTemplates: [PromptTemplate] = [
        .init(label: "Status?", text: "Status?"), .init(label: "Mulai item ini", text: "Mulai item ini"),
        .init(label: "Tandai selesai", text: "Tandai selesai"), .init(label: "Buka PR", text: "Buka PR"),
        .init(label: "Merge aja", text: "merge aja"),
    ]
    static let defaultPrefix = "[Widget Audit #{item}]"
    static let defaultCalendar = "Audit UI"
    static let newInstallWidgets = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr"]

    var url: URL { AppPaths.support.appendingPathComponent("config.json") }

    private let lock = NSLock()
    private var cache: ConfigValue?
    private var lastMod: Date?
    private var lastCheck = Date.distantPast
    /// UserDefaults bisa diganti (uji).
    var defaults: UserDefaults = .standard
    /// Hanya uji: jangan menulis config default ke disk.
    var readOnly = false

    var value: ConfigValue {
        lock.lock(); defer { lock.unlock() }
        if cache == nil || Date().timeIntervalSince(lastCheck) > 2 { reloadLocked(force: false) }
        return cache!
    }

    func reload() { lock.lock(); reloadLocked(force: true); lock.unlock() }

    /// Isi mentah config.json (dict kosong kalau belum ada / rusak).
    func raw() -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return obj
    }

    private func reloadLocked(force: Bool) {
        lastCheck = Date()
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) && !readOnly {
            write(Self.newInstallRaw())
        }
        let mod = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard force || cache == nil || mod != lastMod else { return }
        lastMod = mod
        let exists = fm.fileExists(atPath: url.path)
        var obj: [String: Any] = [:]
        if exists {
            if let data = try? Data(contentsOf: url),
               let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                obj = o
            } else {
                DebugLog.write("config.json tidak valid; pakai nilai terakhir")
                if cache == nil { cache = Self.parse(Self.newInstallRaw(), defaults: defaults) }
                return
            }
        } else {
            obj = Self.newInstallRaw()
        }
        cache = Self.parse(obj, defaults: defaults)
        DebugLog.write("config.json dimuat: backend=\(cache!.backend.rawValue) target=\(cache!.target) repos=\(cache!.repos.map(\.full)) profil=\(cache!.profile.rawValue) widgets=\(cache!.enabledWidgets)")
    }

    /// Config awal untuk instalasi baru: netral, tanpa repo; backend dipilih dari yang terpasang.
    static func newInstallRaw() -> [String: Any] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let backend: BackendKind
        if ["/.local/bin/herdr"].map({ home + $0 }).contains(where: fm.isExecutableFile(atPath:))
            || ["/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"].contains(where: fm.isExecutableFile(atPath:)) {
            backend = .herdr
        } else if ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].contains(where: fm.isExecutableFile(atPath:)) {
            backend = .tmux
        } else {
            backend = .terminal
        }
        return ["version": 2, "repos": [[String: Any]](),
                "terminal": ["backend": backend.rawValue, "target": ""],
                "widgets": ["enabled": newInstallWidgets]]
    }

    static func str(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }

    static func parse(_ obj: [String: Any], defaults: UserDefaults) -> ConfigValue {
        let legacy = obj["version"] == nil
        let term = obj["terminal"] as? [String: Any] ?? [:]
        let org = str(obj["org"]) ?? ""
        var repos: [RepoRef] = ((obj["repos"] as? [[String: Any]]) ?? []).compactMap { r in
            guard var n = str(r["name"]) else { return nil }
            var owner = str(r["owner"]) ?? org
            if n.contains("/") {          // "owner/nama"
                let parts = n.split(separator: "/", maxSplits: 1).map(String.init)
                owner = parts[0]; n = parts[1]
            }
            return RepoRef(owner: owner, name: n, label: str(r["label"]) ?? n, pm: str(r["pm"]) ?? "",
                           path: str(r["path"]).map { PMRules.real($0) } ?? "", workspace: str(r["workspace"]) ?? "",
                           keywords: ((r["keywords"] as? [Any])?.compactMap { $0 as? String }
                                      ?? (r["keywords"] as? String)?.components(separatedBy: ",") ?? [])
                               .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
        // Migrasi lama: UserDefaults `audit.repoURL` (https://github.com/<org>/<repo>) bila config tanpa repo.
        if repos.isEmpty, legacy, let old = str(defaults.string(forKey: "audit.repoURL")),
           let u = URL(string: old), u.host?.contains("github.com") == true {
            let c = u.path.split(separator: "/").map(String.init)
            if c.count >= 2 { repos = [RepoRef(owner: c[0], name: c[1], label: c[1])] }
        }
        var def = str(obj["default"]) ?? repos.first?.name ?? ""
        if let r = repos.first(where: { $0.name.lowercased() == def.lowercased() || $0.label.lowercased() == def.lowercased() }) {
            def = r.name
        }

        let backend = str(term["backend"]).flatMap { BackendKind(rawValue: $0.lowercased()) } ?? .herdr
        let target = str(term["target"]) ?? str(defaults.string(forKey: "prompt.target")) ?? ""

        let profile = ProfileKind.parse(str((obj["profile"] as? [String: Any])?["name"]))
        var enabled: [String]
        if !profile.isDeveloper {
            // Profil lain punya daftar sendiri; widgets.enabled (developer) tidak disentuh.
            let by = (obj["widgets"] as? [String: Any])?["byProfile"] as? [String: Any]
            enabled = (by?[profile.rawValue] as? [String])?.map(WidgetID.normalize) ?? profile.defaultWidgets
        } else if let w = (obj["widgets"] as? [String: Any])?["enabled"] as? [String] {
            enabled = w.map(WidgetID.normalize)
        } else if legacy {
            // Instalasi lama: semua widget, kecuali yang dimatikan lewat menu (`off.<id>`).
            enabled = WidgetID.all.filter { !defaults.bool(forKey: "off.\(WidgetID.windowID($0))") }
        } else {
            enabled = newInstallWidgets
        }

        let pr = obj["prompt"] as? [String: Any] ?? [:]
        var templates = ((pr["templates"] as? [[String: Any]]) ?? []).compactMap { t -> PromptTemplate? in
            guard let l = str(t["label"]) else { return nil }
            return PromptTemplate(label: l, text: (t["text"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? l)
        }
        if pr["templates"] == nil { templates = defaultTemplates }

        let emu = obj["emulator"] as? [String: Any] ?? [:]
        let theme = obj["theme"] as? [String: Any] ?? [:]
        let home = NSHomeDirectory()
        let herdrDefault = [home + "/.local/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? home + "/.local/bin/herdr"
        let tmuxDefault = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? "tmux"

        return ConfigValue(
            org: org, repos: repos, defaultRepo: def,
            backend: backend, target: target,
            terminalApp: str(term["app"]) ?? "Terminal",
            herdrPath: str(term["herdrPath"]).map(expand) ?? herdrDefault,
            herdrSocket: str(term["herdrSocket"]).map(expand)
                ?? ProcessInfo.processInfo.environment["HERDR_SOCKET_PATH"] ?? home + "/.config/herdr/herdr.sock",
            tmuxPath: str(term["tmuxPath"]).map(expand) ?? tmuxDefault,
            follow: str(term["follow"])?.lowercased() == "fixed" ? .fixed : .active,
            enabledWidgets: enabled,
            disabledWidgets: ((obj["widgets"] as? [String: Any])?["disabled"] as? [String] ?? []).map(WidgetID.normalize),
            profile: profile,
            moodboardDir: str((obj["moodboard"] as? [String: Any])?["dir"]).map(expand),
            promptPrefix: (pr["prefix"] as? String) ?? defaultPrefix,
            templates: templates,
            calendarName: str((obj["calendar"] as? [String: Any])?["name"]) ?? defaultCalendar,
            adbPath: str(emu["adbPath"]).map(expand) ?? "",
            emulatorDevice: str(emu["device"]) ?? "",
            emulatorAVD: str(emu["avd"]) ?? "",
            wallpaperDir: str(theme["wallpaperDir"]).map(expand),
            themeName: str(theme["name"]),
            legacy: legacy)
    }

    func write(_ obj: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Ubah config.json (dict mentah) lalu simpan; kunci lain dipertahankan.
    func update(_ change: (inout [String: Any]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var obj = raw()
        change(&obj)
        write(obj)
        reloadLocked(force: true)
    }

    /// Aktifkan/matikan widget di profil aktif; config lama tanpa `widgets.enabled` diberi daftar lengkap dulu.
    /// Developer menulis `widgets.enabled`, profil lain `widgets.byProfile.<nama>`.
    func setWidget(_ id: String, enabled on: Bool) {
        let nid = WidgetID.normalize(id)
        if WidgetID.defaultOn.contains(nid) || WidgetID.profileTools.contains(nid) { return setDefaultOn(nid, enabled: on) }
        let v = value
        update { obj in
            let own = { (w: String) in !WidgetID.profileTools.contains(w) && !WidgetID.defaultOn.contains(w) }
            var list = v.enabledWidgets.filter { $0 != id && own($0) }
            if on { list.append(id) }
            let order = v.profile.available.filter(own)
            list = order.filter(list.contains) + (v.profile.isDeveloper ? list.filter { !order.contains($0) } : [])
            var w = obj["widgets"] as? [String: Any] ?? [:]
            if v.profile.isDeveloper {
                w["enabled"] = list
            } else {
                var by = w["byProfile"] as? [String: Any] ?? [:]
                by[v.profile.rawValue] = list
                w["byProfile"] = by
            }
            obj["widgets"] = w
        }
    }

    /// Widget default-nyala (Dynamic Island): hanya `widgets.disabled` yang diubah, untuk semua profil.
    func setDefaultOn(_ id: String, enabled on: Bool) {
        update { obj in
            var w = obj["widgets"] as? [String: Any] ?? [:]
            var off = ((w["disabled"] as? [String]) ?? []).map(WidgetID.normalize).filter { $0 != id }
            if !on { off.append(id) }
            if off.isEmpty { w.removeValue(forKey: "disabled") } else { w["disabled"] = off }
            obj["widgets"] = w
        }
    }

    /// Ganti profil (config.json `profile.name`); kunci lain dipertahankan.
    func setProfile(_ p: ProfileKind) {
        update { obj in
            var d = obj["profile"] as? [String: Any] ?? [:]
            d["name"] = p.rawValue
            obj["profile"] = d
        }
    }

    /// Folder gambar widget Moodboard (config.json `moodboard.dir`).
    func setMoodboardDir(_ path: String) {
        update { obj in
            var d = obj["moodboard"] as? [String: Any] ?? [:]
            d["dir"] = path
            obj["moodboard"] = d
        }
    }
}

// MARK: - Repo untuk chip PR

/// Fasad lama untuk chip PR (dipakai AuditDetail): kunci PR "<repo>#<n>" atau "<owner>/<repo>#<n>".
enum RepoConfig {
    static var current: ConfigValue { AppConfig.shared.value }
    static var url: URL { AppConfig.shared.url }
    static func reload() { AppConfig.shared.reload() }

    /// Nama repo dari label/alias/nama; repo dengan nama sama di dua org → "owner/nama". Tak dikenal → apa adanya.
    static func resolve(_ s: String) -> String {
        let c = current
        guard let r = c.repo(s) else { return s }
        let dup = c.repos.filter { $0.name.lowercased() == r.name.lowercased() }.count > 1
        return dup ? r.full : r.name
    }

    /// Label pendek repo; tak dikenal → nama repo apa adanya.
    static func label(_ repo: String) -> String {
        if let r = current.repo(repo) { return r.label }
        // "owner/name" not in config: show the repo name only, the owner is in the link.
        return repo.split(separator: "/").last.map(String.init) ?? repo
    }

    /// URL PR GitHub: owner dari config repo (multi-org), lalu "owner/nama" eksplisit, lalu `org` default.
    static func prURL(repo: String, number: String) -> URL? {
        let c = current
        if let r = c.repo(repo) { return URL(string: "https://github.com/\(r.owner)/\(r.name)/pull/\(number)") }
        if repo.contains("/") { return URL(string: "https://github.com/\(repo)/pull/\(number)") }
        guard !c.org.isEmpty else { return nil }
        return URL(string: "https://github.com/\(c.org)/\(repo)/pull/\(number)")
    }
}
