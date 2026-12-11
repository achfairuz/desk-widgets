import SwiftUI
import AppKit

// MARK: - Rencana Ide (ideas.json)
//
// Ide untuk ke depan (bukan tugas yang sedang dikerjakan). AppPaths.support/ideas.json, file yang sama dengan
// `deskctl ide …` (deskwidgets/core.py, aturan target/status/urutan sama):
// {"ideas": [{"id": "1", "title": "…", "note": "…", "target": "bulan ini|bulan depan|kuartal ini|nanti|2027-01",
//             "priority": "Tinggi|Sedang|Rendah", "status": "ide|direncanakan|dikerjakan|selesai|dibuang",
//             "createdAt": "<iso>", "updatedAt": "<iso>", "taskId": "12", "taskProfile": "developer"}]}
// Widget: ketik judul + ↩ untuk menambah (target + prioritas dari chip), klik chip status untuk memajukan
// (ide → direncanakan → dikerjakan → selesai; klik kanan untuk status lain / dibuang), tempat sampah diklik dua kali
// untuk menghapus, "Jadikan tugas" = tugas baru di daftar tugas profil aktif (seperti `deskctl task add`, area "Ide")
// dan ide jadi "dikerjakan" dengan tautan ke id tugas. Ada di semua profil, default nyala (WidgetID.defaultOn).

struct IdeaItem: Identifiable, Equatable {
    var id: String
    var title: String
    var note: String
    var target: String
    var priority: String
    var status: String
    var taskId: String
    var taskProfile: String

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
                            taskId: DataFile.str(d["taskId"]) ?? "", taskProfile: DataFile.str(d["taskProfile"]) ?? "")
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

    /// Ubah field satu ide (title / note / target / priority / status / taskId / taskProfile). Nilai kosong pada
    /// note = hapus. Nilai tidak sah → false, file tidak ditulis.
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
            case "note", "taskId", "taskProfile": clean[k] = v.trimmingCharacters(in: .whitespacesAndNewlines)
            default: return false
            }
        }
        return DataFile.update(url) { obj in
            var items = obj["ideas"] as? [[String: Any]] ?? []
            guard let i = index(items, id) else { return false }
            for (k, v) in clean {
                if k == "note" && v.isEmpty { items[i].removeValue(forKey: k) } else { items[i][k] = v }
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

    enum TaskResult: Equatable {
        case created(String)
        case alreadyTask(String)
        case noTaskFile(String)      // developer: audit.json belum ada (dibuat PM lewat `deskctl audit init`)
        case failed
    }

    /// Jadikan tugas di daftar tugas `profile` (seperti `deskctl ide task`: area "Ide", prioritas + catatan ide,
    /// estimasi 30 menit), lalu ide → "dikerjakan" + taskId/taskProfile.
    static func makeTask(ideasURL: URL, id: String, profile: ProfileKind, tasksDir: URL = AppPaths.support) -> TaskResult {
        guard let it = parse(DataFile.read(ideasURL) ?? [:]).first(where: { $0.id == id }) else { return .failed }
        if !it.taskId.isEmpty { return .alreadyTask(it.taskId) }
        let tasks = AuditStore.fileURL(for: profile, in: tasksDir)
        if profile.isDeveloper && !FileManager.default.fileExists(atPath: tasks.path) { return .noTaskFile(tasks.lastPathComponent) }
        guard let tid = ManualTasks.add(url: tasks, task: it.title, priority: it.priority, area: "Ide",
                                        extra: ["estimateMin": 30, "note": it.note]) else { return .failed }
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
}

// MARK: - Tampilan

struct IdeasWidget: View {
    @Environment(\.palette) private var p
    @Environment(\.profile) private var profile
    @ObservedObject var store: IdeasStore
    @State private var newTitle = ""
    @State private var newTarget = "bulan ini"
    @State private var newPrio = "Sedang"
    @State private var confirmDelete: String?
    @State private var message: String?

    private var openCount: Int { store.items.filter { !$0.isClosed }.count }

    var body: some View {
        KitCard(emoji: "💡", title: "Rencana Ide", captionColor: Comic.cyan, tilt: 0.4,
                trailing: store.items.isEmpty ? nil : "\(openCount) terbuka") {
            VStack(alignment: .leading, spacing: 7) {
                input
                if store.items.isEmpty {
                    KitEmpty(title: "Belum ada ide", hint: "Tulis ide di atas lalu tekan ↩")
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: p.isComic ? 6 : 5) {
                            ForEach(Ideas.grouped(store.items)) { g in
                                header(g)
                                ForEach(g.items) { it in row(it) }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                if let e = store.error ?? message {
                    Text(store.error != nil ? "⚠︎ \(e)" : e).font(p.body(10)).foregroundStyle(store.error != nil ? p.accent : p.textSoft)
                        .lineLimit(2)
                }
            }
        }
    }

    // MARK: Tambah

    private var input: some View {
        VStack(alignment: .leading, spacing: 5) {
            KitField(placeholder: "Ide baru… ↩", text: $newTitle, onSubmit: submit)
            HStack(spacing: 5) {
                choice(Ideas.label(newTarget), help: "Target ide baru (klik untuk ganti)") {
                    newTarget = Ideas.targets[((Ideas.targets.firstIndex(of: newTarget) ?? -1) + 1) % Ideas.targets.count]
                }
                choice(newPrio, dot: prioColor(newPrio), help: "Prioritas ide baru (klik untuk ganti)") {
                    newPrio = AuditPrio.levels[((AuditPrio.levels.firstIndex(of: newPrio) ?? 0) + 1) % AuditPrio.levels.count]
                }
                Spacer(minLength: 0)
                KitButton(title: "Tambah", primary: true, help: "Tambah ide (↩)", action: submit)
            }
        }
    }

    private func submit() {
        let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.add(t, target: newTarget, priority: newPrio)
        newTitle = ""
    }

    @ViewBuilder
    private func choice(_ title: String, dot: Color? = nil, help: String, action: @escaping () -> Void) -> some View {
        if p.isComic {
            Button(title.uppercased(), action: action)
                .buttonStyle(StickerButtonStyle(fill: dot ?? Comic.cyan.opacity(0.6), size: 11, tilt: 0))
                .lineLimit(1).fixedSize().pointingHand().help(help)
        } else {
            Button(action: action) {
                HStack(spacing: 4) {
                    if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                    Text(title)
                }
                .font(Theme.font(10.5, .semibold)).foregroundStyle(p.ink).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(p.soft))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).pointingHand().help(help)
        }
    }

    // MARK: Daftar

    private func header(_ g: Ideas.Group) -> some View {
        HStack(spacing: 5) {
            Text(p.isComic ? Ideas.label(g.target).uppercased() : Ideas.label(g.target))
                .font(p.isComic ? Comic.title(12) : Theme.font(10.5, .bold)).foregroundStyle(p.text)
            Text("\(g.items.filter { !$0.isClosed }.count)").font(p.label(9.5)).foregroundStyle(p.textSoft)
            Rectangle().fill(p.isComic ? Comic.ink.opacity(0.5) : p.line.opacity(0.6)).frame(height: p.isComic ? 1.5 : 1)
        }
        .padding(.top, 3)
    }

    private func row(_ it: IdeaItem) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: { store.set(it.id, ["status": Ideas.next(it.status)]) }) { statusChip(it.status) }
                .buttonStyle(.plain).pointingHand()
                .help("Klik: ubah ke \(Ideas.statusLabel(Ideas.next(it.status)).lowercased()) · klik kanan: status lain")
                .contextMenu { statusMenu(it) }
            VStack(alignment: .leading, spacing: 1) {
                Text(it.title).font(p.body(11.5, bold: !p.isComic)).foregroundStyle(p.text).lineLimit(2)
                    .strikethrough(it.isClosed, color: p.textSoft)
                let sub = [it.note.isEmpty ? nil : it.note, it.taskId.isEmpty ? nil : "→ tugas #\(it.taskId)"].compactMap { $0 }
                if !sub.isEmpty {
                    Text(sub.joined(separator: " · ")).font(p.isComic ? Comic.bold(9.5) : Theme.font(9.5)).foregroundStyle(p.textSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .contextMenu { rowMenu(it) }
            Circle().fill(prioColor(it.priority)).frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(p.isComic ? Comic.ink : .clear, lineWidth: 1))
                .help("Prioritas \(it.priority)")
            if it.taskId.isEmpty && !it.isClosed {
                KitIconButton(system: "arrow.right.circle", help: "Jadikan tugas (daftar tugas profil ini)") { makeTask(it) }
            }
            deleteButton(it)
        }
        .kitRow()
        .opacity(it.isClosed ? 0.6 : 1)
    }

    @ViewBuilder
    private func deleteButton(_ it: IdeaItem) -> some View {
        let armed = confirmDelete == it.id
        if p.isComic {
            Button(armed ? "HAPUS?" : "✕") { delete(it) }
                .buttonStyle(StickerButtonStyle(fill: armed ? Comic.red : .white, text: armed ? .white : Comic.ink, size: 10, tilt: 0))
                .fixedSize().pointingHand()
                .help(armed ? "Klik sekali lagi untuk menghapus" : "Hapus ide ini")
        } else {
            Button(action: { delete(it) }) {
                if armed {
                    Text("Hapus?").font(Theme.font(10, .bold)).foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(Color(hex: 0xE5484D)))
                } else {
                    Image(systemName: "trash").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.inkSoft)
                        .frame(width: 20, height: 20).background(Circle().fill(p.soft))
                }
            }
            .buttonStyle(.plain).pointingHand()
            .help(armed ? "Klik sekali lagi untuk menghapus" : "Hapus ide ini")
        }
    }

    @ViewBuilder
    private func statusMenu(_ it: IdeaItem) -> some View {
        ForEach(Ideas.statuses, id: \.self) { s in
            Button((s == it.status ? "✓ " : "") + Ideas.statusLabel(s)) { store.set(it.id, ["status": s]) }
        }
    }

    @ViewBuilder
    private func rowMenu(_ it: IdeaItem) -> some View {
        Menu("Status") { statusMenu(it) }
        Menu("Target") {
            ForEach(targetChoices(it), id: \.self) { t in
                Button((t == it.target ? "✓ " : "") + Ideas.label(t)) { store.set(it.id, ["target": t]) }
            }
        }
        Menu("Prioritas") {
            ForEach(AuditPrio.levels, id: \.self) { l in
                Button((l == it.priority ? "✓ " : "") + l) { store.set(it.id, ["priority": l]) }
            }
        }
        if it.taskId.isEmpty { Button("Jadikan tugas") { makeTask(it) } }
        Divider()
        Button("Hapus") { store.remove(it.id) }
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
        let (txt, fill): (String, Color) = switch s {
        case "direncanakan": ("◐ rencana", p.isComic ? Comic.cyan : Color(hex: 0x8AB4FF, alpha: p.isAnime ? 0.5 : 0.55))
        case "dikerjakan": ("● dikerjakan", p.isComic ? Comic.yellow : p.accent.opacity(p.isAnime ? 0.6 : 0.45))
        case "selesai": ("✓ selesai", p.isComic ? Comic.blue.opacity(0.35) : Color(hex: 0x7BD389, alpha: p.isAnime ? 0.45 : 0.5))
        case "dibuang": ("✖ dibuang", p.isComic ? Comic.ink.opacity(0.15) : Color(hex: 0xC9A3A8, alpha: p.isAnime ? 0.4 : 0.45))
        default: ("○ ide", p.isComic ? .white : p.soft)
        }
        return Group {
            if p.isComic {
                Text(txt.uppercased()).font(Comic.title(10)).foregroundStyle(Comic.ink)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(fill).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
            } else {
                Text(txt).font(Theme.font(10, .bold)).foregroundStyle(p.ink)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(fill))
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
        case .noTaskFile(let f): say("\(f) belum ada; minta PM membuatnya (deskctl audit init)")
        case .failed: say("Gagal membuat tugas dari ide #\(it.id)")
        }
    }

    private func say(_ s: String) {
        message = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if message == s { message = nil } }
    }
}
