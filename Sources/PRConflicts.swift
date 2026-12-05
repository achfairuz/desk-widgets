import SwiftUI
import AppKit
import UserNotifications

// MARK: - Badge "Konflik": PR tugas review / menunggu-pr yang konflik dengan base branch
//
// Port dari deskwidgets/conflicts.py (aturan sama, file state sama: AppPaths.support/pr-conflicts.json, dipakai
// bersama `deskctl audit conflicts` dan `deskctl serve`). Tiap `conflicts.interval` dtk (default 300, min 60) —
// kecuali proses lain baru saja mengecek (checkedAt) — tiap PR ditanya lewat
// `gh api repos/<owner>/<repo>/pulls/<n> --jq '{mergeable,mergeable_state,state,merged}'` (HANYA BACA):
// mergeable false / mergeable_state "dirty" → konflik; mergeable null (GitHub masih menghitung) → hasil lama dipakai;
// merged / closed / bersih → tanpa badge. Tanpa gh / belum `gh auth login` → tidak ada badge (alasan di `problem`).
// Konflik baru: notifikasi sekali (dari perubahan file state, siapa pun yang mengecek) dan satu baris catatan
// harian "#<id> PR <repo#n> konflik" (notes.autoLog, ditulis oleh proses yang menemukannya).
// config.json: conflicts.enabled (default true), conflicts.interval, conflicts.notify, conflicts.ghPath.

enum PRConflicts {
    static let watched = ["review", "menunggu-pr"]
    static let defaultInterval: TimeInterval = 300
    static let minInterval: TimeInterval = 60

    struct Settings: Equatable {
        var enabled = true
        var interval: TimeInterval = PRConflicts.defaultInterval
        var notify = true
        var ghPath = ""
    }

    static func rawConfig() -> [String: Any] {
        guard let d = try? Data(contentsOf: AppConfig.shared.url),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return o
    }

    static func settings(_ raw: [String: Any] = rawConfig()) -> Settings {
        var s = Settings()
        guard let a = raw["conflicts"] as? [String: Any] else { return s }
        if let e = a["enabled"] as? Bool { s.enabled = e }
        if let i = (a["interval"] as? NSNumber)?.doubleValue { s.interval = max(minInterval, i) }
        if let n = a["notify"] as? Bool { s.notify = n }
        s.ghPath = a["ghPath"] as? String ?? ""
        return s
    }

    static func ghPath(_ s: Settings) -> String? {
        if !s.ghPath.isEmpty { return FileManager.default.isExecutableFile(atPath: s.ghPath) ? s.ghPath : nil }
        return ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: PR yang dicek

    struct Target: Equatable { let item: String, pr: String, owner: String, repo: String, number: String }

    /// Kunci PR tugas selama statusnya dipantau (review / menunggu-pr), selain itu [].
    static func keys(status: String, pr: String?) -> [String] {
        guard watched.contains(status), let pr, !pr.isEmpty else { return [] }
        return AuditDetail.prNumbers(pr)
    }

    static func ownerRepo(_ repo: String) -> (String, String)? {
        let c = RepoConfig.current
        let name = repo.isEmpty ? c.defaultRepo : repo
        guard !name.isEmpty else { return nil }
        if let r = c.repo(name), !r.owner.isEmpty { return (r.owner, r.name) }
        if let i = name.firstIndex(of: "/") { return (String(name[..<i]), String(name[name.index(after: i)...])) }
        return c.org.isEmpty ? nil : (c.org, name)
    }

    static func targets() -> [Target] {
        guard let d = try? Data(contentsOf: AppPaths.support.appendingPathComponent("audit.json")),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [] }
        var out: [Target] = [], seen = Set<String>()
        for it in (o["items"] as? [[String: Any]]) ?? [] {
            let id = (it["id"] as? String) ?? (it["id"] as? NSNumber)?.stringValue ?? ""
            let status = ((it["status"] as? String) ?? "belum").lowercased()
            for k in keys(status: status, pr: it["pr"] as? String) {
                let (repo, n) = AuditDetail.prParts(k)
                guard let (owner, name) = ownerRepo(repo), seen.insert("\(id)|\(k)").inserted else { continue }
                out.append(Target(item: id, pr: k, owner: owner, repo: name, number: n))
            }
        }
        return out
    }

    // MARK: Jawaban GitHub

    /// state: conflict | clean | unknown | merged | closed (sama dengan conflicts.classify).
    static func classify(_ o: [String: Any]) -> (state: String, mergeableState: String) {
        let ms = o["mergeable_state"] as? String ?? ""
        if o["merged"] as? Bool == true { return ("merged", ms) }
        if (o["state"] as? String ?? "open").lowercased() != "open" { return ("closed", ms) }
        if o["mergeable"] as? Bool == false || ms == "dirty" { return ("conflict", ms) }
        if o["mergeable"] == nil || o["mergeable"] is NSNull { return ("unknown", ms) }
        return ("clean", ms)
    }

    static func authProblem(_ r: RunResult) -> String? {
        let low = (r.stderr + "\n" + r.stdout).lowercased()
        if r.status == 4 || low.contains("gh auth login") || low.contains("not logged") || low.contains("authentication required")
            || low.contains("bad credentials") || low.contains("http 401") {
            return "gh belum login ke GitHub (jalankan: gh auth login)"
        }
        return nil
    }

    // MARK: State (pr-conflicts.json)

    static var stateURL: URL { AppPaths.support.appendingPathComponent("pr-conflicts.json") }

    static func readState() -> [String: Any] {
        guard let d = try? Data(contentsOf: stateURL),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return o
    }

    static func entries(_ st: [String: Any]) -> [[String: Any]] {
        ((st["prs"] as? [[String: Any]]) ?? []).filter { $0["pr"] is String && $0["item"] != nil }
    }

    static func itemID(_ e: [String: Any]) -> String { (e["item"] as? String) ?? (e["item"] as? NSNumber)?.stringValue ?? "" }

    static func now() -> String { AgentAttention.now() }

    static func parse(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// Cek terakhir (oleh proses mana pun) lebih lama dari interval.
    static func isDue(_ st: [String: Any], interval: TimeInterval) -> Bool {
        guard let t = parse(st["checkedAt"]) else { return true }
        return Date().timeIntervalSince(t) >= interval * 0.95
    }

    /// Sama dengan conflicts.merge: null / gagal → state lama; konflik baru → `fresh`; PR tak dipantau → dibuang.
    static func merge(_ prev: [[String: Any]], _ wanted: [Target], _ results: [String: [String: String]],
                      now: String = now()) -> (entries: [[String: Any]], fresh: [[String: Any]]) {
        var old: [String: [String: Any]] = [:]
        for e in prev { old["\(itemID(e))|\(e["pr"] as? String ?? "")"] = e }
        var out: [[String: Any]] = [], fresh: [[String: Any]] = []
        for t in wanted {
            let o = old["\(t.item)|\(t.pr)"] ?? [:]
            var e: [String: Any] = ["item": t.item, "pr": t.pr]
            let r = results[t.pr]
            if let r, r["error"] == nil, let st = r["state"], st != "unknown" {
                e["state"] = st
                e["mergeableState"] = r["mergeableState"] ?? ""
                e["checkedAt"] = now
            } else {
                e["state"] = o["state"] as? String ?? "unknown"
                if let ms = o["mergeableState"] as? String, !ms.isEmpty { e["mergeableState"] = ms }
                if let c = o["checkedAt"] { e["checkedAt"] = c }
                if let err = r?["error"] { e["error"] = err }
            }
            if e["state"] as? String == "conflict" {
                if o["state"] as? String == "conflict" {
                    e["since"] = o["since"] ?? now
                } else {
                    e["since"] = now
                    fresh.append(e)
                }
            }
            out.append(e)
        }
        return (out, fresh)
    }

    static func write(_ entries: [[String: Any]], problem: String?, checked: String?) {
        var obj: [String: Any] = ["version": 1, "updatedAt": now(), "prs": entries]
        obj["problem"] = problem ?? NSNull()
        obj["checkedAt"] = checked ?? readState()["checkedAt"] ?? NSNull()
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    /// Kunci yang sama dengan deskctl (`core.locked`): <data>/.deskctl.lock dengan flock.
    static func locked<T>(_ f: () -> T) -> T {
        let fd = open(AppPaths.support.appendingPathComponent(".deskctl.lock").path, O_RDWR | O_CREAT, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return f()
    }

    /// Satu putaran cek (di thread latar). Mengembalikan konflik baru.
    @discardableResult
    static func check(_ s: Settings) -> [[String: Any]] {
        let wanted = targets()
        var results: [String: [String: String]] = [:]
        var problem: String?
        if let gh = ghPath(s) {
            for t in wanted where results[t.pr] == nil {
                let r = ProcRunner.run(TermCommand(exe: gh, args: ["api", "repos/\(t.owner)/\(t.repo)/pulls/\(t.number)", "--jq",
                                                                   "{mergeable,mergeable_state,state,merged}"]), timeout: 20)
                if r.status != 0 {
                    if let p = authProblem(r) { problem = p; break }
                    let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    results[t.pr] = ["error": msg.isEmpty ? "gh gagal (exit \(r.status))" : String(msg.prefix(200))]
                } else if let o = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any] {
                    let c = classify(o)
                    results[t.pr] = ["state": c.state, "mergeableState": c.mergeableState]
                } else {
                    results[t.pr] = ["error": "gh: keluaran tidak dikenal"]
                }
            }
        } else {
            problem = "gh (GitHub CLI) tidak ditemukan: pasang dari https://cli.github.com lalu gh auth login, atau atur conflicts.ghPath"
        }
        let fresh: [[String: Any]] = locked {
            if let problem {
                write([], problem: problem, checked: nil)
                return []
            }
            let m = merge(entries(readState()), wanted, results)
            write(m.entries, problem: nil, checked: now())
            return m.fresh
        }
        for e in fresh { NotesAutoLog.append("#\(itemID(e)) PR \(e["pr"] as? String ?? "") konflik") }
        DebugLog.write("conflicts: asked \(results.count) problem=\(problem ?? "-") fresh=\(fresh.count)")
        return fresh
    }

    static func disable() {
        locked { write([], problem: "cek konflik PR dimatikan (conflicts.enabled = false)", checked: nil) }
    }
}

/// Baris otomatis di catatan hari ini (sama dengan core.note_autolog): "HH:MM <teks>", kecuali notes.autoLog false
/// atau baris terakhir sudah sama.
enum NotesAutoLog {
    static func enabled() -> Bool {
        guard let n = PRConflicts.rawConfig()["notes"] as? [String: Any], let v = n["autoLog"] else { return true }
        if let b = v as? Bool { return b }
        if let s = v as? String { return !["false", "0", "off", "no"].contains(s.lowercased()) }
        if let x = v as? NSNumber { return x.intValue != 0 }
        return true
    }

    static func append(_ text: String) {
        guard enabled() else { return }
        PRConflicts.locked {
            let dir = AppPaths.support.appendingPathComponent("notes", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd"
            let url = dir.appendingPathComponent(df.string(from: Date()) + ".txt")
            let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let last = old.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
            if last.replacingOccurrences(of: #"^\d{1,2}[:.]\d{2} "#, with: "", options: .regularExpression) == text { return }
            df.dateFormat = "HH:mm"
            let sep = old.isEmpty || old.hasSuffix("\n") ? "" : "\n"
            try? (old + sep + df.string(from: Date()) + " " + text + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Watcher

@MainActor
final class PRConflictWatcher: ObservableObject {
    static let shared = PRConflictWatcher()

    /// id tugas → kunci PR yang konflik (dari pr-conflicts.json).
    @Published private(set) var byItem: [String: [String]] = [:]
    @Published private(set) var problem: String?

    private var timer: Timer?
    private var lastMod: Date?
    private var lastWatch: [String]?
    private var nextCheck = Date.distantPast
    private var inFlight = false
    /// "item|pr|since" yang sudah diberi notifikasi (atau sudah ada saat app mulai).
    private var notified: Set<String>?
    private let queue = DispatchQueue(label: "deskwidgets.conflicts")

    func start() {
        reload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.tick() }
    }

    /// PR konflik untuk tugas ini: hanya selama statusnya review / menunggu-pr dan PR itu masih tercatat di tugas.
    func conflicts(_ it: AuditItem) -> [String] {
        guard let bad = byItem[it.id] else { return [] }
        return PRConflicts.keys(status: it.status, pr: it.pr).filter(bad.contains)
    }

    /// Baca ulang pr-conflicts.json kalau berubah (ditulis app ini, deskctl serve, atau deskctl audit conflicts).
    func reload(force: Bool = false) {
        let url = PRConflicts.stateURL
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard force || mod != lastMod else { return }
        lastMod = mod
        let st = PRConflicts.readState()
        var m: [String: [String]] = [:]
        var bad: [[String: Any]] = []
        for e in PRConflicts.entries(st) where e["state"] as? String == "conflict" {
            m[PRConflicts.itemID(e), default: []].append(e["pr"] as? String ?? "")
            bad.append(e)
        }
        if m != byItem { byItem = m }
        let p = st["problem"] as? String
        if p != problem { problem = p }
        // Notifikasi sekali per konflik baru, siapa pun yang menemukannya; konflik yang sudah ada saat app mulai tidak.
        let ids = Set(bad.map { "\(PRConflicts.itemID($0))|\($0["pr"] as? String ?? "")|\($0["since"] as? String ?? "")" })
        if let known = notified {
            let s = PRConflicts.settings()
            for e in bad {
                let k = "\(PRConflicts.itemID(e))|\(e["pr"] as? String ?? "")|\(e["since"] as? String ?? "")"
                if !known.contains(k) && s.notify { notify(e) }
            }
            notified = known.union(ids)
        } else {
            notified = ids
        }
    }

    /// Berhenti mengecek (profil tanpa PR); badge yang ada dikosongkan.
    func stop() {
        guard timer != nil else { return }
        timer?.invalidate(); timer = nil
        if !byItem.isEmpty { byItem = [:] }
        lastMod = nil
    }

    private func tick() {
        guard timer != nil else { return }
        reload()
        guard !inFlight else { return }
        let s = PRConflicts.settings()
        guard s.enabled else {
            if !PRConflicts.entries(PRConflicts.readState()).isEmpty || problem == nil {
                PRConflicts.disable()
                reload()
            }
            return
        }
        inFlight = true
        let force = Date() >= nextCheck
        let last = lastWatch
        queue.async {
            let watch = PRConflicts.targets().map { "\($0.item)|\($0.pr)" }.sorted()
            let st = PRConflicts.readState()
            let saved = PRConflicts.entries(st).map { "\(PRConflicts.itemID($0))|\($0["pr"] as? String ?? "")" }.sorted()
            let changed = watch != last
            var ran = false
            if changed || force {
                // Proses lain (deskctl serve / CLI) baru saja mengecek PR yang sama: tidak perlu bertanya lagi.
                if saved != watch || PRConflicts.isDue(st, interval: s.interval) {
                    PRConflicts.check(s)
                    ran = true
                }
            }
            Task { @MainActor in
                self.inFlight = false
                self.lastWatch = watch
                if changed || force { self.nextCheck = Date().addingTimeInterval(min(s.interval, 60)) }
                if ran { self.reload() }
            }
        }
    }

    private func notify(_ e: [String: Any]) {
        let id = PRConflicts.itemID(e), pr = e["pr"] as? String ?? ""
        let c = UNMutableNotificationContent()
        c.title = "PR konflik"
        c.body = "#\(id) PR \(AuditDetail.prLabel(pr)) konflik dengan base branch: rebase dulu"
        let req = UNNotificationRequest(identifier: "desk-widgets-conflict-\(id)-\(pr)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in DebugLog.write("conflict notification err=\(String(describing: err))") }
    }

    /// Hanya untuk render offscreen (--render-screenshots): baca state tanpa notifikasi / cek.
    func preview() {
        notified = []
        reload(force: true)
    }
}

// MARK: - Badge

/// Chip "Konflik" (klasik) / stiker "KONFLIK!" (komik) untuk tugas yang PR-nya konflik dengan base branch.
struct ConflictChip: View {
    @Environment(\.palette) private var p
    @ObservedObject private var w = PRConflictWatcher.shared
    let item: AuditItem

    static func ink(_ p: Palette) -> Color { p.isAnime ? Color(hex: 0xFFC2AD) : Color(hex: 0xA8321A) }
    static let fill = Color(hex: 0xFF7A4D)
    static let comicFill = Color(hex: 0xFF7A3D)

    static func help(_ keys: [String]) -> String {
        "PR \(keys.map(AuditDetail.prLabel).joined(separator: ", ")) konflik dengan base branch: rebase dulu"
    }

    var body: some View {
        let keys = w.conflicts(item)
        if !keys.isEmpty {
            Group {
                if p.isComic {
                    Text("KONFLIK!").font(Comic.title(10.5)).foregroundStyle(Comic.ink)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 4)
                        .background(Self.comicFill)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                        .rotationEffect(.degrees(2))
                } else {
                    (Text(Image(systemName: "exclamationmark.triangle.fill")).font(.system(size: 7.5, weight: .heavy)) + Text(" Konflik"))
                        .font(Theme.font(9.5, .bold)).foregroundStyle(Self.ink(p))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Capsule().fill(Self.fill.opacity(p.isAnime ? 0.38 : 0.26)))
                        .overlay(Capsule().strokeBorder(Self.ink(p).opacity(0.7), lineWidth: 0.8))
                }
            }
            .help(Self.help(keys))
        }
    }
}

/// Peringatan di bagian "Pull request" popup detail.
struct ConflictNote: View {
    @Environment(\.palette) private var p
    @ObservedObject private var w = PRConflictWatcher.shared
    let item: AuditItem

    var body: some View {
        let keys = w.conflicts(item)
        if !keys.isEmpty {
            if p.isComic {
                Text(ConflictChip.help(keys).uppercased()).font(Comic.bold(11)).foregroundStyle(Comic.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(ConflictChip.comicFill)
                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
            } else {
                Label(ConflictChip.help(keys), systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.font(11, .semibold)).foregroundStyle(ConflictChip.ink(p))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
