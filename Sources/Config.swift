import Foundation

// MARK: - config.json (per pengguna)
//
// AppPaths.support/config.json. Skema (semua kunci opsional kecuali yang dipakai):
// {
//   "version": 2,
//   "org": "<owner default>", "default": "<repo default>",
//   "repos": [{"owner": "<org>", "name": "<repo>", "label": "<chip>"}],
//   "terminal": {"backend": "herdr|tmux|terminal", "target": "…", "app": "Terminal|iTerm2",
//                "herdrPath": "…", "herdrSocket": "…", "tmuxPath": "…"},
//   "widgets": {"enabled": ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"]},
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
    var full: String { "\(owner)/\(name)" }
}

struct PromptTemplate: Equatable, Sendable {
    let label: String
    let text: String
}

enum WidgetID {
    /// Widget berjendela (urutan = urutan menu) + pmDialog (popup, tanpa jendela).
    static let all = ["audit", "calendar", "schedule", "timer", "notes", "prompt", "pmDialog", "herdr", "emulator"]
    static let titles: [String: String] = [
        "audit": "Audit", "calendar": "Kalender", "schedule": "Jadwal", "timer": "Timer", "notes": "Catatan",
        "prompt": "Prompt PM", "pmDialog": "Popup izin PM", "herdr": "herdr", "emulator": "Emulator Android",
    ]
    /// Nama lama / alias → id.
    static func normalize(_ s: String) -> String {
        switch s.lowercased() {
        case "timeline", "jadwal", "schedule": return "schedule"
        case "pmdialog", "pm-dialog", "dialog": return "pmDialog"
        case "kalender", "calendar": return "calendar"
        case "catatan", "notes": return "notes"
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
    var enabledWidgets: [String]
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
        DebugLog.write("config.json dimuat: backend=\(cache!.backend.rawValue) target=\(cache!.target) repos=\(cache!.repos.map(\.full)) widgets=\(cache!.enabledWidgets)")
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
            return RepoRef(owner: owner, name: n, label: str(r["label"]) ?? n)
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

        var enabled: [String]
        if let w = (obj["widgets"] as? [String: Any])?["enabled"] as? [String] {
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
            enabledWidgets: enabled,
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

    /// Aktifkan/matikan widget; config lama tanpa `widgets.enabled` diberi daftar lengkap dulu.
    func setWidget(_ id: String, enabled on: Bool) {
        let cur = value.enabledWidgets
        update { obj in
            var list = cur.filter { $0 != id }
            if on { list.append(id) }
            list = WidgetID.all.filter(list.contains) + list.filter { !WidgetID.all.contains($0) }
            var w = obj["widgets"] as? [String: Any] ?? [:]
            w["enabled"] = list
            obj["widgets"] = w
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
