import SwiftUI
import AppKit

// MARK: - Rencana Ide (ideas.json)
//
// Ide untuk ke depan (bukan tugas yang sedang dikerjakan). AppPaths.support/ideas.json, file yang sama dengan
// `deskctl ide …` (deskwidgets/core.py, aturan target/status/urutan sama):
// {"ideas": [{"id": "1", "title": "…", "note": "…", "target": "bulan ini|bulan depan|kuartal ini|nanti|2027-01",
//             "priority": "Tinggi|Sedang|Rendah", "status": "ide|direncanakan|dikerjakan|selesai|dibuang",
//             "createdAt": "<iso>", "updatedAt": "<iso>", "taskId": "12", "taskProfile": "developer",
//             "repo": "stack", "appliedAt": "<iso>", "appliedTo": "stack/pm"}]}
// Widget: ketik judul + ↩ untuk menambah (target / prioritas / repo dari menu kecil di kotak input), klik chip status
// untuk memajukan (ide → direncanakan → dikerjakan → selesai; klik kanan untuk status lain / dibuang). Aksi saat
// kursor di atas baris: "Terapkan" (kirim ide ke sesi PM repo-nya, lihat Ideas.matchRepo / IdeaApply), "Jadikan
// tugas" (tugas baru di daftar tugas profil aktif, area "Ide"; ide jadi "dikerjakan" dengan tautan ke id tugas) dan
// hapus (klik dua kali). Klik kanan baris: status, target, prioritas, repo, Salin, dll. Ide selesai / dibuang dikumpulkan
// di bagian "Selesai (n)" yang bisa diciutkan. Ada di semua profil, default nyala (WidgetID.defaultOn).

struct IdeaItem: Identifiable, Equatable {
    var id: String
    var title: String
    var note: String
    var target: String
    var priority: String
    var status: String
    var taskId: String
    var taskProfile: String
    var repo: String = ""
    var appliedAt: String = ""
    var appliedTo: String = ""

    var isClosed: Bool { status == "selesai" || status == "dibuang" }
}

enum Ideas {
    static let statuses = ["ide", "direncanakan", "dikerjakan", "selesai", "dibuang"]
    /// Target relatif (urutan chip saat menambah); bulan tertentu ditulis "YYYY-MM".
    static let targets = ["bulan ini", "bulan depan", "kuartal ini", "nanti"]
    static let months = ["Jan", "Feb", "Mar", "Apr", "Mei", "Jun", "Jul", "Agu", "Sep", "Okt", "Nov", "Des"]

    /// Target dari teks (alias seperti deskctl); nil = tidak dikenal.
    static func normalizeTarget(_ s: String?) -> String? {
        let l = (s ?? "").lowercased().replacingOccurrences(of: "[\\s_-]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        switch l {
        case "", "nanti", "later", "someday", "kapan kapan", "suatu saat": return "nanti"
        case "bulan ini", "bulanini", "ini", "this month", "month": return "bulan ini"
        case "bulan depan", "depan", "next month", "next": return "bulan depan"
        case "kuartal ini", "kuartal", "q", "quarter", "this quarter": return "kuartal ini"
        default:
            let parts = l.split(separator: " ")
            guard parts.count == 2, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), (1...12).contains(m) else { return nil }
            return String(format: "%04d-%02d", y, m)
        }
    }

    /// (bulan, urutan): terdekat dulu (bulan yang sudah lewat paling awal), "nanti" paling akhir.
    static func rank(_ target: String, today: Date = Date(), calendar: Calendar = .current) -> (Int, Int) {
        let c = calendar.dateComponents([.year, .month], from: today)
        let y = c.year ?? 2000, m = c.month ?? 1
        let now = y * 12 + m - 1
        switch target {
        case "bulan ini": return (now, 0)
        case "bulan depan": return (now + 1, 1)
        case "kuartal ini": return (now + 2 - (m - 1) % 3, 2)
        default:
            if let (yy, mm) = month(target) { return (yy * 12 + mm - 1, 3) }
            return (1_000_000_000, 9)
        }
    }

    static func month(_ target: String) -> (Int, Int)? {
        let p = target.split(separator: "-")
        guard p.count == 2, p[0].count == 4, let y = Int(p[0]), let m = Int(p[1]), (1...12).contains(m) else { return nil }
        return (y, m)
    }

    /// Judul kelompok: "Bulan ini", "Jan 2027", "Nanti".
    static func label(_ target: String) -> String {
        if let (y, m) = month(target) { return "\(months[m - 1]) \(y)" }
        return target.prefix(1).uppercased() + target.dropFirst()
    }

    /// Klik chip status: ide → direncanakan → dikerjakan → selesai → ide; dibuang → ide.
    static func next(_ status: String) -> String {
        switch status {
        case "ide": return "direncanakan"
        case "direncanakan": return "dikerjakan"
        case "dikerjakan": return "selesai"
        default: return "ide"
        }
    }

    static func statusLabel(_ s: String) -> String {
        switch s {
        case "direncanakan": return "Rencana"
        case "dikerjakan": return "Dikerjakan"
        case "selesai": return "Selesai"
        case "dibuang": return "Dibuang"
        default: return "Ide"
        }
    }

    static func parse(_ obj: [String: Any]) -> [IdeaItem] {
        ((obj["ideas"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, d in
            guard let t = DataFile.str(d["title"])?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            let st = DataFile.str(d["status"]) ?? ""
            let pr = DataFile.str(d["priority"]) ?? ""
            return IdeaItem(id: DataFile.str(d["id"]) ?? "\(i + 1)", title: t,
                            note: DataFile.str(d["note"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                            target: normalizeTarget(DataFile.str(d["target"])) ?? "nanti",
                            priority: AuditPrio.levels.contains(pr) ? pr : "Sedang",
                            status: statuses.contains(st) ? st : "ide",
                            taskId: DataFile.str(d["taskId"]) ?? "", taskProfile: DataFile.str(d["taskProfile"]) ?? "",
                            repo: DataFile.str(d["repo"]) ?? "", appliedAt: DataFile.str(d["appliedAt"]) ?? "",
                            appliedTo: DataFile.str(d["appliedTo"]) ?? "")
        }
    }

    struct Group: Identifiable {
        let target: String
        let items: [IdeaItem]
        var id: String { target }
    }

    /// Kelompok per target (terdekat dulu); di dalamnya ide terbuka dulu, lalu prioritas, lalu id.
    static func grouped(_ items: [IdeaItem], today: Date = Date(), calendar: Calendar = .current) -> [Group] {
        let by = Dictionary(grouping: items, by: \.target)
        func key(_ it: IdeaItem) -> (Int, Int, Int, String) {
            (it.isClosed ? 1 : 0, AuditPrio.levels.firstIndex(of: it.priority) ?? 1, Int(it.id) ?? Int.max, it.id)
        }
        return by.keys.sorted { a, b in
            let ra = rank(a, today: today, calendar: calendar), rb = rank(b, today: today, calendar: calendar)
            return ra != rb ? (ra.0, ra.1) < (rb.0, rb.1) : a < b
        }.map { t in Group(target: t, items: by[t]!.sorted { key($0) < key($1) }) }
    }

    // MARK: File (kunci + tulis atomik lewat DataFile.update, sama dengan deskctl)

    private static func index(_ items: [[String: Any]], _ id: String) -> Int? {
        items.indices.first { (DataFile.str(items[$0]["id"]) ?? "\($0 + 1)") == id }
    }

    /// Tambah ide (status "ide"). Mengembalikan id baru; judul kosong / target tak dikenal → nil.
    @discardableResult
    static func add(url: URL, title: String, target: String = "nanti", priority: String = "Sedang", note: String = "") -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let tg = normalizeTarget(target) else { return nil }
        var newID: String?
        DataFile.update(url, empty: ["ideas": [[String: Any]]()]) { obj in
            var items = obj["ideas"] as? [[String: Any]] ?? []
            let id = DataFile.nextID(items)
            var it: [String: Any] = ["id": id, "title": t, "target": tg, "priority": AuditPrio.levels.contains(priority) ? priority : "Sedang",
                                     "status": "ide", "createdAt": ManualTasks.iso()]
            let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty { it["note"] = n }
            items.append(it)
            obj["ideas"] = items
            newID = id
            return true
        }
        return newID
    }

    /// Ubah field satu ide (title / note / target / priority / status / taskId / taskProfile / repo / appliedAt /
    /// appliedTo). Nilai kosong pada note / repo / appliedAt / appliedTo = hapus. Nilai tidak sah → false, file tidak ditulis.
    @discardableResult
    static func set(url: URL, id: String, _ fields: [String: String]) -> Bool {
        var clean: [String: String] = [:]
        for (k, v) in fields {
            switch k {
            case "title":
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { return false }
                clean[k] = t
            case "target":
                guard let t = normalizeTarget(v) else { return false }
                clean[k] = t
            case "priority": guard AuditPrio.levels.contains(v) else { return false }; clean[k] = v
            case "status": guard statuses.contains(v) else { return false }; clean[k] = v
            case "note", "taskId", "taskProfile", "repo", "appliedAt", "appliedTo":
                clean[k] = v.trimmingCharacters(in: .whitespacesAndNewlines)
            default: return false
            }
        }
        return DataFile.update(url) { obj in
            var items = obj["ideas"] as? [[String: Any]] ?? []
            guard let i = index(items, id) else { return false }
            for (k, v) in clean {
                if ["note", "repo", "appliedAt", "appliedTo"].contains(k) && v.isEmpty { items[i].removeValue(forKey: k) } else { items[i][k] = v }
            }
            items[i]["updatedAt"] = ManualTasks.iso()
            obj["ideas"] = items
            return true
        }
    }

    @discardableResult
    static func remove(url: URL, id: String) -> Bool {
        DataFile.update(url) { obj in
            var items = obj["ideas"] as? [[String: Any]] ?? []
            guard let i = index(items, id) else { return false }
            items.remove(at: i)
            obj["ideas"] = items
            return true
        }
    }

    // MARK: Terapkan (sama dengan core.py idea_repo_match / idea_apply_text)

    struct RepoMatch: Equatable {
        /// nil = tidak yakin (tidak ada / lebih dari satu yang cocok): jangan menebak, tanya pengguna.
        let repo: RepoRef?
        /// "field", "teks", "kata kunci", atau "".
        let via: String
        /// Pilihan untuk pengguna: repo yang cocok, kalau tidak ada: semua repo.
        let choices: [RepoRef]
    }

    /// `term` disebut sebagai kata utuh di `text` ("stack", "app#12"; bukan "apps", "my-app", "stacking").
    static func mentions(_ text: String, _ term: String) -> Bool {
        guard !term.isEmpty, term != "/" else { return false }
        let pat = #"(?<![\w./-])"# + NSRegularExpression.escapedPattern(for: term.lowercased()) + #"(?![\w-])"#
        return text.lowercased().range(of: pat, options: .regularExpression) != nil
    }

    /// Repo sebuah ide, berurutan: (1) field repo; (2) label / nama / owner/nama repo disebut di judul atau catatan;
    /// (3) `repos[].keywords`. Tepat satu repo = itu; lebih dari satu atau tidak ada = tidak menebak.
    static func matchRepo(_ it: IdeaItem, _ c: ConfigValue) -> RepoMatch {
        if !it.repo.isEmpty, let r = c.repo(it.repo) { return RepoMatch(repo: r, via: "field", choices: [r]) }
        let text = it.title + "\n" + it.note
        let steps: [(String, (RepoRef) -> [String])] = [("teks", { [$0.label, $0.name, $0.full] }), ("kata kunci", { $0.keywords })]
        for (via, terms) in steps {
            let hit = c.repos.filter { r in terms(r).contains { mentions(text, $0) } }
            if hit.count == 1 { return RepoMatch(repo: hit[0], via: via, choices: hit) }
            if hit.count > 1 { return RepoMatch(repo: nil, via: "", choices: hit) }
        }
        return RepoMatch(repo: nil, via: "", choices: c.repos)
    }

    /// Teks yang dikirim ke PM saat "Terapkan".
    static func applyText(_ it: IdeaItem) -> String {
        var lines = ["[Widget Ide #\(it.id)] Terapkan ide: \(it.title)"]
        if !it.note.isEmpty { lines.append(it.note) }
        lines.append("Target: \(month(it.target) != nil ? label(it.target) : it.target) · Prioritas: \(it.priority)")
        lines.append("Buat tugasnya (deskctl audit add) lalu kerjakan sesuai alur biasa.")
        return lines.joined(separator: "\n")
    }

    enum TaskResult: Equatable {
        case created(String)
        case alreadyTask(String)
        case failed
    }

    /// Jadikan tugas di daftar tugas `profile` (seperti `deskctl ide task`: area "Ide", prioritas + catatan ide,
    /// estimasi 30 menit), lalu ide → "dikerjakan" + taskId/taskProfile. File tugas yang belum ada dibuat, juga
    /// audit.json di profil developer (seperti `deskctl audit add`).
    static func makeTask(ideasURL: URL, id: String, profile: ProfileKind, tasksDir: URL = AppPaths.support) -> TaskResult {
        guard let it = parse(DataFile.read(ideasURL) ?? [:]).first(where: { $0.id == id }) else { return .failed }
        if !it.taskId.isEmpty { return .alreadyTask(it.taskId) }
        let tasks = AuditStore.fileURL(for: profile, in: tasksDir)
        guard let tid = ManualTasks.add(url: tasks, task: it.title, priority: it.priority, area: "Ide",
                                        extra: ["estimateMin": 30, "note": it.note],
                                        listTitle: profile.isDeveloper ? "Audit UI" : "Tugas") else { return .failed }
        set(url: ideasURL, id: id, ["status": "dikerjakan", "taskId": tid, "taskProfile": profile.rawValue])
        return .created(tid)
    }
}

@MainActor
final class IdeasStore: JSONWatchStore {
    static let fileURL = DataFile.url("ideas.json")
    @Published var items: [IdeaItem] = []

    init(watch: Bool = true) { super.init(url: Self.fileURL, watch: watch) }

    override func parse(_ obj: [String: Any]) {
        let l = Ideas.parse(obj)
        if l != items { items = l }
    }

    func add(_ title: String, target: String, priority: String) {
        if Ideas.add(url: url, title: title, target: target, priority: priority) != nil { reload(force: true) }
    }

    func set(_ id: String, _ fields: [String: String]) {
        if Ideas.set(url: url, id: id, fields) { reload(force: true) }
    }

    func remove(_ id: String) {
        if Ideas.remove(url: url, id: id) { reload(force: true) }
    }

    func makeTask(_ id: String, profile: ProfileKind) -> Ideas.TaskResult {
        let r = Ideas.makeTask(ideasURL: url, id: id, profile: profile)
        reload(force: true)
        return r
    }

    /// Setelah "Terapkan" terkirim: dikerjakan + repo + waktu + pane PM.
    func markApplied(_ id: String, repo: RepoRef, pm: PaneOrigin) {
        set(id, ["status": "dikerjakan", "repo": repo.label, "appliedAt": ManualTasks.iso(), "appliedTo": pm.label])
    }
}

/// Menu AppKit kecil yang dibuka di posisi kursor; aksi dijalankan lewat closure.
@MainActor
final class PopupMenu: NSObject {
    enum Entry {
        case header(String)
        case item(String, Bool, () -> Void)
        case separator
    }
    private var actions: [() -> Void] = []

    static func show(_ entries: [Entry]) {
        let owner = PopupMenu()
        let menu = NSMenu()
        menu.autoenablesItems = false
        for e in entries {
            switch e {
            case .header(let t): menu.addItem(NSMenuItem.sectionHeader(title: t))
            case .separator: menu.addItem(.separator())
            case .item(let t, let on, let a):
                let it = NSMenuItem(title: t, action: #selector(run(_:)), keyEquivalent: "")
                it.target = owner
                it.tag = owner.actions.count
                it.state = on ? .on : .off
                owner.actions.append(a)
                menu.addItem(it)
            }
        }
        // popUp berjalan modal sampai menu ditutup; `owner` tetap hidup selama itu.
        withExtendedLifetime(owner) { _ = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
    }

    @objc private func run(_ sender: NSMenuItem) { actions[sender.tag]() }
}

/// "Terapkan": cari sesi PM yang hidup untuk repo ide (RepoPM, jalur yang sama dengan rute tugas: repos[].pm, sesi PM
/// dengan cwd di repos[].path atau tab "pm" workspace repo, pane herdr "<ws>/pm"), lalu kirim Ideas.applyText ke sana.
/// Keduanya menjalankan proses (herdr/tmux): panggil di luar main thread.
enum IdeaApply {
    /// Pane PM yang berisi Claude per label repo (nil = tidak ada sesi PM yang hidup).
    nonisolated static func findPMs(_ repos: [RepoRef], _ c: ConfigValue, rules: PMRules, sessions: [PMSession]) -> [String: PaneOrigin] {
        let needHerdr = c.backend == .herdr || sessions.contains { $0.backend == .herdr }
        let herdr = needHerdr ? PMRouter.herdrPMs(c, rules: rules) : nil
        var out: [String: PaneOrigin] = [:]
        for r in repos {
            out[r.label] = RepoPM.candidates(r, c, sessions: sessions, herdrPMs: herdr, rules: rules)
                .first { PMRouter.paneClaude($0.backend, $0.pane, c) != false }
        }
        return out
    }

    /// nil = terkirim, selain itu pesan kesalahan.
    nonisolated static func send(_ text: String, to pm: PaneOrigin, _ c: ConfigValue, dryRun: Bool) -> String? {
        PMRouter.backend(pm.backend, pane: pm.pane, c).send(text, dryRun: dryRun)
    }

    /// Sama dengan PromptStore.dryRun (UserDefaults `prompt.dryRun` atau `--debug-prompt-dry-run`).
    static var dryRun: Bool {
        UserDefaults.standard.bool(forKey: "prompt.dryRun") || ProcessInfo.processInfo.arguments.contains("--debug-prompt-dry-run")
    }
}



// MARK: - Tampilan

struct IdeasWidget: View {
    @Environment(\.palette) private var p
    @Environment(\.profile) private var profile
    @ObservedObject var store: IdeasStore
    @State private var newTitle = ""
    @State private var newTarget = "bulan ini"
    @State private var newPrio = "Sedang"
    @State private var newRepo = ""
    @State private var confirmDelete: String?
    @State private var message: String?
    @State private var hovered: String? = ProcessInfo.processInfo.environment["DESKWIDGETS_DEBUG_IDEA_HOVER"]
    @State private var apply: ApplyState?
    @State private var debugApplied = false
    @AppStorage("ideas.showClosed") private var showClosed = false

    /// "Terapkan" yang sedang berjalan untuk satu ide (strip kecil di bawah barisnya, bukan popover: popover SwiftUI
    /// tidak andal di jendela level desktop).
    struct ApplyState: Equatable {
        enum Phase: Equatable {
            case finding
            /// Repo belum jelas: pilihan repo + PM yang hidup per label.
            case choose([RepoRef], [String: PaneOrigin])
            case confirm(RepoRef, PaneOrigin)
            case sending
        }
        let id: String
        var phase: Phase
    }

    private var config: ConfigValue { AppConfig.shared.value }
    private var openItems: [IdeaItem] { store.items.filter { !$0.isClosed } }
    private var closedItems: [IdeaItem] { store.items.filter(\.isClosed) }

    var body: some View {
        KitCard(emoji: "💡", title: "Rencana Ide", captionColor: Comic.cyan, tilt: 0.4,
                trailing: store.items.isEmpty ? nil : "\(openItems.count) terbuka") {
            VStack(alignment: .leading, spacing: 8) {
                inputBar
                if store.items.isEmpty {
                    KitEmpty(title: "Belum ada ide", hint: "Ketik ide lalu ↩")
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: p.isComic ? 5 : 4) {
                            ForEach(Ideas.grouped(openItems)) { g in
                                sectionHeader(Ideas.label(g.target), count: g.items.count)
                                ForEach(g.items) { it in row(it) }
                            }
                            if openItems.isEmpty {
                                Text("Semua ide sudah selesai. Ketik ide baru lalu ↩").font(p.body(10.5)).foregroundStyle(p.textSoft)
                                    .padding(.vertical, 6)
                            }
                            if !closedItems.isEmpty { closedSection }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                if let e = store.error ?? message {
                    Text(store.error != nil ? "⚠︎ \(e)" : e).font(p.body(10)).foregroundStyle(store.error != nil ? p.accent : p.textSoft)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear(perform: debugPreview)
    }

    // MARK: Kotak input

    private var inputBar: some View {
        HStack(spacing: 5) {
            TextField("Ide baru…", text: $newTitle)
                .textFieldStyle(.plain)
                .font(p.body(12))
                .foregroundStyle(p.text)
                .onSubmit(submit)
                .frame(maxWidth: .infinity)
            optionsMenu
            addButton
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
        .background {
            if p.isComic {
                Rectangle().fill(.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
            } else {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                shape.fill(p.isAnime ? Color.white.opacity(0.10) : p.soft.opacity(0.55))
                    .overlay(shape.strokeBorder(p.line.opacity(p.isAnime ? 0.8 : 0.9), lineWidth: 1))
            }
        }
    }

    /// Satu menu kecil untuk ide baru: target, prioritas, repo. Labelnya "● Bulan ini · stack ⌄". Menu AppKit
    /// (PopupMenu), karena Menu SwiftUI bergaya borderless membuang titik warna dan susunan label.
    private var optionsMenu: some View {
        Button(action: showOptions) {
            HStack(spacing: 4) {
                Circle().fill(prioColor(newPrio)).frame(width: 6, height: 6)
                    .overlay(Circle().strokeBorder(p.isComic ? Comic.ink : .clear, lineWidth: 1))
                Text(([Ideas.label(newTarget)] + (newRepo.isEmpty ? [] : [newRepo])).joined(separator: " · "))
                    .font(p.isComic ? Comic.bold(10.5) : Theme.font(10, .semibold))
                    .foregroundStyle(p.text.opacity(0.8))
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(p.textSoft)
            }
            .fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background {
                if p.isComic {
                    Rectangle().fill(Comic.yellow.opacity(0.5)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                } else {
                    Capsule().fill(p.isAnime ? Color.white.opacity(0.10) : Color.white.opacity(0.7))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("Target, prioritas, dan repo ide baru (prioritas \(newPrio))")
    }

    private func showOptions() {
        var e: [PopupMenu.Entry] = [.header("Target")]
        e += Ideas.targets.map { t in .item(Ideas.label(t), t == newTarget) { newTarget = t } }
        e += [.separator, .header("Prioritas")]
        e += AuditPrio.levels.map { l in .item(l, l == newPrio) { newPrio = l } }
        if !config.repos.isEmpty {
            e += [.separator, .header("Repo"), .item("Otomatis (dari judul)", newRepo.isEmpty) { newRepo = "" }]
            e += config.repos.map { r in .item(r.label, r.label == newRepo) { newRepo = r.label } }
        }
        PopupMenu.show(e)
    }

    private var addButton: some View {
        let empty = newTitle.trimmingCharacters(in: .whitespaces).isEmpty
        return Button(action: submit) {
            Image(systemName: "plus").font(.system(size: 10, weight: .heavy))
                .foregroundStyle(p.isComic ? Comic.ink : (empty ? p.textSoft : .white))
                .frame(width: 22, height: 22)
                .background {
                    if p.isComic {
                        Rectangle().fill(empty ? .white : Comic.red).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                    } else {
                        Circle().fill(empty ? AnyShapeStyle(p.soft) : AnyShapeStyle(p.accent))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointingHand().help("Tambah ide (↩)")
    }

    private func submit() {
        let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.add(t, target: newTarget, priority: newPrio)
        if !newRepo.isEmpty, let id = store.items.filter({ $0.title == t }).map(\.id).max(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
            store.set(id, ["repo": newRepo])
        }
        newTitle = ""
    }

    // MARK: Daftar

    private func sectionHeader(_ title: String, count: Int, chevron: Bool? = nil) -> some View {
        HStack(spacing: 5) {
            if let chevron {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(p.textSoft)
                    .rotationEffect(.degrees(chevron ? 90 : 0))
            }
            Text(p.isComic ? title.uppercased() : title)
                .font(p.isComic ? Comic.title(12) : Theme.font(10.5, .bold))
                .foregroundStyle(p.isComic ? Comic.ink : p.textSoft)
            Text("\(count)")
                .font(p.isComic ? Comic.title(10) : Theme.font(9, .bold))
                .foregroundStyle(p.text)
                .padding(.horizontal, 5).padding(.vertical, 0.5)
                .background {
                    if p.isComic {
                        Rectangle().fill(Comic.yellow).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1))
                    } else {
                        Capsule().fill(p.soft)
                    }
                }
            Rectangle().fill(p.isComic ? Comic.ink.opacity(0.35) : p.line.opacity(0.45)).frame(height: 1)
        }
        .padding(.top, 4).padding(.horizontal, 2)
    }

    private var closedSection: some View {
        VStack(alignment: .leading, spacing: p.isComic ? 5 : 4) {
            Button { withAnimation(Motion.anim(.easeOut(duration: 0.2))) { showClosed.toggle() } } label: {
                sectionHeader("Selesai", count: closedItems.count, chevron: showClosed).contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointingHand()
            .help(showClosed ? "Ciutkan ide selesai / dibuang" : "Tampilkan ide selesai / dibuang")
            if showClosed {
                ForEach(closedItems.sorted { (Int($0.id) ?? 0) > (Int($1.id) ?? 0) }) { it in row(it) }
            }
        }
    }

    private func row(_ it: IdeaItem) -> some View {
        let hover = hovered == it.id || confirmDelete == it.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.title)
                        .font(p.body(11.5, bold: !p.isComic))
                        .foregroundStyle(p.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .strikethrough(it.status == "dibuang", color: p.textSoft)
                    meta(it)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(it.note.isEmpty ? it.title : "\(it.title)\n\n\(it.note)")
                Button(action: { store.set(it.id, ["status": Ideas.next(it.status)]) }) { statusChip(it.status) }
                    .buttonStyle(.plain).pointingHand()
                    .help("Klik: ubah ke \(Ideas.statusLabel(Ideas.next(it.status)).lowercased()) · klik kanan: status lain")
                    .contextMenu { statusMenu(it) }
            }
            if let a = apply, a.id == it.id { applyStrip(it, a) }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        // Aksi saat hover menutupi ujung baris meta (bukan menggeser judul / chip status).
        .overlay(alignment: .bottomTrailing) {
            if hover && apply?.id != it.id {
                actions(it)
                    .padding(2)
                    .background {
                        if p.isComic {
                            Rectangle().fill(Comic.yellow).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                        } else {
                            Capsule().fill(p.isAnime ? Color(hex: 0x3A2D5E) : Color.white)
                                .shadow(color: p.shadow.opacity(0.8), radius: 3, y: 1)
                        }
                    }
                    .padding(.trailing, 6).padding(.bottom, 4)
                    .transition(.opacity)
            }
        }
        .background {
            if p.isComic {
                Rectangle().fill(hover ? Comic.yellow.opacity(0.35) : .white)
                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hover ? p.accent.opacity(p.isAnime ? 0.16 : 0.10) : p.rowFill)
            }
        }
        .contentShape(Rectangle())
        .background(HoverTracker { inside in
            withAnimation(Motion.anim(.easeOut(duration: 0.12))) {
                if inside { hovered = it.id } else if hovered == it.id { hovered = nil }
            }
        })
        .contextMenu { rowMenu(it) }
        .opacity(it.isClosed ? 0.55 : 1)
    }

    /// Baris kecil di bawah judul: ● prioritas · repo · → tugas #N / → dikirim ke PM stack · catatan.
    private func meta(_ it: IdeaItem) -> some View {
        let font = p.isComic ? Comic.bold(9.5) : Theme.font(9.5, .medium)
        var parts: [Text] = [Text(Image(systemName: "circle.fill")).font(.system(size: 5.5)).foregroundColor(prioColor(it.priority))
                             + Text(" " + it.priority)]
        if !it.appliedAt.isEmpty {
            parts.append(Text("→ dikirim ke PM \(it.repo.isEmpty ? it.appliedTo : it.repo)").foregroundColor(p.isComic ? Comic.ink : p.accent))
        } else if !it.repo.isEmpty {
            parts.append(Text(Image(systemName: "shippingbox")) + Text(" " + it.repo))
        }
        if !it.taskId.isEmpty { parts.append(Text("→ tugas #\(it.taskId)")) }
        if !it.note.isEmpty { parts.append(Text(it.note)) }
        let joined = parts.dropFirst().reduce(parts[0]) { $0 + Text("  ·  ") + $1 }
        return joined.font(font).foregroundStyle(p.textSoft).lineLimit(1).truncationMode(.tail)
    }

    private func actions(_ it: IdeaItem) -> some View {
        HStack(spacing: 3) {
            if !it.isClosed {
                miniButton("paperplane.fill", help: "Terapkan: kirim ide ini ke PM repo-nya") { startApply(it) }
                if it.taskId.isEmpty {
                    miniButton("checklist", help: "Jadikan tugas (daftar tugas profil ini)") { makeTask(it) }
                }
            }
            deleteButton(it)
        }
    }

    private func miniButton(_ system: String, help: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint ?? p.text)
                .frame(width: 20, height: 20)
                .background {
                    if p.isComic {
                        Rectangle().fill(.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                    } else {
                        Circle().fill(p.isAnime ? Color.white.opacity(0.10) : p.soft.opacity(0.7))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointingHand().help(help)
    }

    @ViewBuilder
    private func deleteButton(_ it: IdeaItem) -> some View {
        if confirmDelete == it.id {
            Button(action: { delete(it) }) {
                Text(p.isComic ? "HAPUS?" : "Hapus?").font(p.isComic ? Comic.title(10) : Theme.font(9.5, .bold)).foregroundStyle(.white)
                    .fixedSize().padding(.horizontal, 6).frame(height: 20)
                    .background {
                        if p.isComic { Rectangle().fill(Comic.red).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2)) }
                        else { Capsule().fill(Color(hex: 0xE5484D)) }
                    }
            }
            .buttonStyle(.plain).pointingHand().help("Klik sekali lagi untuk menghapus")
        } else {
            miniButton("trash", help: "Hapus ide ini", tint: p.isComic ? Comic.ink : Color(hex: 0xE5484D).opacity(0.85)) { delete(it) }
        }
    }

    // MARK: Terapkan

    @ViewBuilder
    private func applyStrip(_ it: IdeaItem, _ a: ApplyState) -> some View {
        HStack(spacing: 5) {
            switch a.phase {
            case .finding, .sending:
                ProgressView().controlSize(.mini)
                Text(a.phase == .finding ? "Mencari PM…" : "Mengirim…").font(p.body(10)).foregroundStyle(p.textSoft)
                Spacer(minLength: 0)
            case .confirm(let r, let pm):
                let question = HStack(spacing: 5) {
                    Image(systemName: "paperplane.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(p.isComic ? Comic.ink : p.accent)
                    Text("Kirim ke PM \(r.label) (\(pm.label))?").font(p.body(10.5, bold: true)).foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let buttons = HStack(spacing: 5) {
                    KitButton(title: "Batal") { apply = nil }
                    KitButton(title: "Kirim", primary: true, help: "Kirim ide #\(it.id) ke PM \(r.label)") { send(it, r, pm) }
                }
                // Kartu sempit: pertanyaan di atas, tombol di bawah (tidak dipotong).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { question.fixedSize(); Spacer(minLength: 4); buttons }
                    VStack(alignment: .leading, spacing: 5) { question; HStack { Spacer(minLength: 0); buttons } }
                }
            case .choose(let repos, let pms):
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(repos.isEmpty ? "Belum ada repo di config" : "Ke repo mana?").font(p.body(10.5, bold: true)).foregroundStyle(p.text)
                        Spacer(minLength: 0)
                        KitButton(title: "Batal") { apply = nil }
                    }
                    FlowRow(spacing: 4) {
                        ForEach(repos, id: \.label) { r in
                            Button { choose(it, r, pms[r.label]) } label: {
                                HStack(spacing: 3) {
                                    Circle().fill(pms[r.label] != nil ? Color(hex: 0x3CB371) : p.textSoft.opacity(0.5)).frame(width: 5, height: 5)
                                    Text(r.label).font(p.isComic ? Comic.bold(10) : Theme.font(10, .semibold)).foregroundStyle(p.text)
                                    if let pm = pms[r.label] {
                                        Text(pm.label).font(p.isComic ? Comic.hand(9) : Theme.font(9)).foregroundStyle(p.textSoft)
                                    }
                                }
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background {
                                    if p.isComic { Rectangle().fill(.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2)) }
                                    else { Capsule().fill(p.isAnime ? Color.white.opacity(0.14) : Color.white.opacity(0.85)) }
                                }
                            }
                            .buttonStyle(.plain).pointingHand()
                            .help(pms[r.label] != nil ? "PM \(r.label) hidup di \(pms[r.label]!.label)" : "Tidak ada sesi PM yang hidup untuk \(r.label)")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background {
            if p.isComic {
                Rectangle().fill(Comic.yellow.opacity(0.4)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.isAnime ? Color.white.opacity(0.08) : Color.white.opacity(0.7))
            }
        }
    }

    /// Klik "Terapkan": repo jelas → cari PM-nya → konfirmasi; tidak jelas → pilihan repo (dengan PM yang hidup).
    private func startApply(_ it: IdeaItem) {
        let c = config
        guard !c.repos.isEmpty else { say("Belum ada repo di config (deskctl repo add …)"); return }
        let m = Ideas.matchRepo(it, c)
        let rules = PMRules.current
        apply = ApplyState(id: it.id, phase: .finding)
        let repos = m.repo.map { [$0] } ?? m.choices
        DispatchQueue.global(qos: .userInitiated).async {
            let sessions = PMRouter.readSessions(rules: rules)
            let pms = IdeaApply.findPMs(repos, c, rules: rules, sessions: sessions)
            Task { @MainActor in
                guard apply?.id == it.id else { return }
                if let r = m.repo {
                    if let pm = pms[r.label] {
                        apply = ApplyState(id: it.id, phase: .confirm(r, pm))
                    } else {
                        apply = nil
                        say("Tidak ada sesi PM yang hidup untuk repo \(r.label); ide #\(it.id) tidak dikirim")
                    }
                } else {
                    apply = ApplyState(id: it.id, phase: .choose(repos, pms))
                }
            }
        }
    }

    private func choose(_ it: IdeaItem, _ r: RepoRef, _ pm: PaneOrigin?) {
        store.set(it.id, ["repo": r.label])          // pilihan disimpan di ide
        guard let pm else {
            apply = nil
            say("Tidak ada sesi PM yang hidup untuk repo \(r.label); ide #\(it.id) tidak dikirim")
            return
        }
        apply = ApplyState(id: it.id, phase: .confirm(r, pm))
    }

    private func send(_ it: IdeaItem, _ r: RepoRef, _ pm: PaneOrigin) {
        let c = config, dry = IdeaApply.dryRun, text = Ideas.applyText(it)
        apply = ApplyState(id: it.id, phase: .sending)
        DispatchQueue.global(qos: .userInitiated).async {
            let err = IdeaApply.send(text, to: pm, c, dryRun: dry)
            Task { @MainActor in
                apply = nil
                if let err {
                    say("Gagal mengirim ide #\(it.id) ke PM \(r.label): \(err)")
                } else {
                    store.markApplied(it.id, repo: r, pm: pm)
                    say("Ide #\(it.id) dikirim ke PM \(r.label) (\(pm.label))\(dry ? " · dry-run" : "")")
                }
            }
        }
    }

    /// Render uji (`DESKWIDGETS_DEBUG_IDEA_APPLY=<id>` atau `<id>:choose`): tampilkan strip Terapkan tanpa herdr.
    private func debugPreview() {
        guard !debugApplied, let v = ProcessInfo.processInfo.environment["DESKWIDGETS_DEBUG_IDEA_APPLY"],
              let it = store.items.first(where: { $0.id == v.split(separator: ":").first.map(String.init) }) else { return }
        debugApplied = true
        let c = config
        if v.hasSuffix(":choose") || Ideas.matchRepo(it, c).repo == nil {
            let pms = Dictionary(uniqueKeysWithValues: c.repos.prefix(1).map { ($0.label, PaneOrigin(pane: "w2:p1", tab: "\($0.pmWorkspace)/pm")) })
            apply = ApplyState(id: it.id, phase: .choose(c.repos, pms))
        } else if let r = Ideas.matchRepo(it, c).repo {
            apply = ApplyState(id: it.id, phase: .confirm(r, PaneOrigin(pane: "w2:p1", tab: "\(r.pmWorkspace)/pm")))
        }
    }

    // MARK: Menu klik kanan

    private func check(_ on: Bool) -> String { on ? "✓ " : "" }

    @ViewBuilder
    private func statusMenu(_ it: IdeaItem) -> some View {
        ForEach(Ideas.statuses, id: \.self) { s in
            Button(check(s == it.status) + Ideas.statusLabel(s)) { store.set(it.id, ["status": s]) }
        }
    }

    @ViewBuilder
    private func rowMenu(_ it: IdeaItem) -> some View {
        Button("Salin") { copy(it) }
        if !it.isClosed { Button("Terapkan (kirim ke PM)…") { startApply(it) } }
        if it.taskId.isEmpty { Button("Jadikan tugas") { makeTask(it) } }
        Divider()
        Menu("Status") { statusMenu(it) }
        Menu("Target") {
            ForEach(targetChoices(it), id: \.self) { t in
                Button(check(t == it.target) + Ideas.label(t)) { store.set(it.id, ["target": t]) }
            }
        }
        Menu("Prioritas") {
            ForEach(AuditPrio.levels, id: \.self) { l in
                Button(check(l == it.priority) + l) { store.set(it.id, ["priority": l]) }
            }
        }
        if !config.repos.isEmpty {
            Menu("Repo") {
                Button(check(it.repo.isEmpty) + "Otomatis (dari judul)") { store.set(it.id, ["repo": ""]) }
                ForEach(config.repos, id: \.label) { r in
                    Button(check(r.label == it.repo) + r.label) { store.set(it.id, ["repo": r.label]) }
                }
            }
        }
        Divider()
        Button("Hapus") { store.remove(it.id) }
    }

    /// Judul + catatan ke clipboard.
    private func copy(_ it: IdeaItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(it.note.isEmpty ? it.title : "\(it.title)\n\(it.note)", forType: .string)
        say("Ide #\(it.id) disalin")
    }

    /// Target relatif + enam bulan berikutnya (YYYY-MM) + target ide itu sendiri.
    private func targetChoices(_ it: IdeaItem) -> [String] {
        let cal = Calendar.current
        let months = (2...7).compactMap { cal.date(byAdding: .month, value: $0, to: Date()) }.map {
            String(format: "%04d-%02d", cal.component(.year, from: $0), cal.component(.month, from: $0))
        }
        var out = Ideas.targets.filter { $0 != "nanti" } + months + ["nanti"]
        if !out.contains(it.target) { out.insert(it.target, at: out.count - 1) }
        return out
    }

    private func statusChip(_ s: String) -> some View {
        let fill: Color = switch s {
        case "direncanakan": p.isComic ? Comic.cyan : Color(hex: 0x8AB4FF, alpha: p.isAnime ? 0.45 : 0.4)
        case "dikerjakan": p.isComic ? Comic.yellow : p.accent.opacity(p.isAnime ? 0.55 : 0.35)
        case "selesai": p.isComic ? Comic.blue.opacity(0.35) : Color(hex: 0x7BD389, alpha: p.isAnime ? 0.4 : 0.45)
        case "dibuang": p.isComic ? Comic.ink.opacity(0.12) : Color(hex: 0xC9A3A8, alpha: p.isAnime ? 0.35 : 0.4)
        default: p.isComic ? .white : (p.isAnime ? Color.white.opacity(0.12) : Color.white.opacity(0.8))
        }
        let txt = Ideas.statusLabel(s)
        return Group {
            if p.isComic {
                Text(txt.uppercased()).font(Comic.title(9.5)).foregroundStyle(Comic.ink)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(fill).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
            } else {
                Text(txt).font(Theme.font(9, .bold)).foregroundStyle(p.ink)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(fill))
                    .overlay(Capsule().strokeBorder(p.line.opacity(s == "ide" ? 0.8 : 0), lineWidth: 1))
            }
        }
        .lineLimit(1).fixedSize()
        .animation(Motion.anim(.spring(response: 0.3, dampingFraction: 0.7)), value: s)
    }

    private func prioColor(_ prio: String) -> Color { AuditPrio.color(prio, comic: p.isComic) }

    private func delete(_ it: IdeaItem) {
        if confirmDelete == it.id {
            confirmDelete = nil
            store.remove(it.id)
        } else {
            confirmDelete = it.id
            let id = it.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if confirmDelete == id { confirmDelete = nil } }
        }
    }

    private func makeTask(_ it: IdeaItem) {
        switch store.makeTask(it.id, profile: profile) {
        case .created(let tid): say("Ide #\(it.id) → tugas #\(tid) (\(profile.isDeveloper ? "Audit" : profile.taskTitle))")
        case .alreadyTask(let tid): say("Ide #\(it.id) sudah jadi tugas #\(tid)")
        case .failed: say("Gagal membuat tugas dari ide #\(it.id)")
        }
    }

    private func say(_ s: String) {
        message = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if message == s { message = nil } }
    }
}
