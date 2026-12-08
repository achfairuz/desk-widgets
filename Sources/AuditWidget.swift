import SwiftUI
import Combine

/// Satu baris tugas di audit.json. Semua field opsional supaya file yang tidak lengkap tetap terbaca.
struct AuditItem: Identifiable, Equatable {
    var id: String
    var area: String
    var task: String
    var scale: String
    var priority: String
    /// belum | berjalan | menunggu-pr | review | revisi | hold | selesai | dibatalkan (nilai lain tampil sebagai "belum").
    var status: String
    var estimateMin: Int?
    var startedAt: Date?
    var finishedAt: Date?
    var pr: String?
    var note: String?
    var revisions: Int = 0
    var revisionStartedAt: Date?
    var revisionMin: Int?
    var revisionNote: String?   // catatan revisi terakhir (dari history)
    var history: [AuditEvent] = []
    var createdAt: Date?
    var cancelledAtRaw: Date?
    /// Hanya saat hold: status sebelum hold, alasan, dan waktu mulai hold (deskctl audit hold).
    var holdFrom: String?
    var holdReason: String?
    var heldAt: Date?
    /// Pertama kali terlihat oleh app (cadangan kalau createdAt/startedAt tidak ada).
    var firstSeen: Date?
    /// Hanya di tampilan per tanggal: tugas lanjutan dari hari sebelumnya (hari dibuat).
    var carriedFrom: Date?
    /// Hanya di tampilan tanggal lampau: status tidak bisa diturunkan dari history (pakai status sekarang).
    var statusApprox = false

    var isDone: Bool { status == "selesai" }
    /// Dibatalkan (`deskctl audit cancel`): tidak dihitung selesai, tidak lanjut ke hari berikutnya.
    var isCancelled: Bool { status == "dibatalkan" }
    /// Selesai atau dibatalkan (tidak terbuka lagi).
    var isClosed: Bool { isDone || isCancelled }
    var cancelledAt: Date? { cancelledAtRaw ?? history.last(where: { $0.kind == "batal" })?.at }
    var cancelReason: String? { history.last(where: { $0.kind == "batal" })?.note }
    var isRevision: Bool { status == "revisi" }
    /// Sedang digarap: pengerjaan pertama atau revisi.
    var isRunning: Bool { status == "berjalan" || status == "revisi" }
    /// Dijeda sementara (`deskctl audit hold`); bukan batal, tetap terbawa ke hari berikutnya.
    var isHold: Bool { status == "hold" }
    /// Kode selesai, PR belum dibuka (`deskctl audit waitpr`).
    var isWaitingPR: Bool { status == "menunggu-pr" }
    /// Alasan hold: field holdReason, kalau tidak ada dari history "hold" terakhir.
    var holdNote: String? { holdReason ?? history.last(where: { $0.kind == "hold" })?.note }
    var holdSince: Date? { heldAt ?? history.last(where: { $0.kind == "hold" })?.at }
    /// Urutan di daftar: digarap → menunggu PR → review → hold → belum → selesai → batal.
    var statusRank: Int {
        switch status {
        case "berjalan", "revisi": return 0
        case "menunggu-pr": return 1
        case "review": return 2
        case "hold": return 3
        case "selesai": return 5
        case "dibatalkan": return 6
        default: return 4
        }
    }
}

/// Satu entri `history` di audit.json (ditulis deskctl): mulai | menunggu-pr | review | revisi | hold | lanjut |
/// selesai | batal. `to`: status tujuan entri "lanjut" (resume dari hold).
struct AuditEvent: Equatable {
    var at: Date
    var kind: String
    var note: String?
    var to: String? = nil
}

/// Filter daftar di widget Audit UI (disimpan di UserDefaults `audit.filter`).
enum AuditFilter: String, CaseIterable {
    case semua, aktif, menungguPR = "menunggu-pr", hold, belum, selesai, batal
    var label: String {
        switch self {
        case .semua: return "Semua"
        case .aktif: return "Aktif"
        case .menungguPR: return "Menunggu PR"
        case .hold: return "Hold"
        case .belum: return "Belum"
        case .selesai: return "Selesai"
        case .batal: return "Batal"
        }
    }
    /// Chip yang hanya tampil kalau ada itemnya (atau sedang dipilih).
    var optional: Bool { self == .menungguPR || self == .hold || self == .batal }
    var help: String {
        switch self {
        case .aktif: return "Berjalan, revisi, menunggu PR, dan review"
        case .menungguPR: return "Kode selesai, PR belum dibuka"
        case .hold: return "Dijeda sementara (bukan batal)"
        default: return "Tampilkan \(label.lowercased())"
        }
    }
    func matches(_ it: AuditItem) -> Bool {
        switch self {
        case .semua: return true
        case .aktif: return ["berjalan", "menunggu-pr", "review", "revisi"].contains(it.status)
        case .menungguPR: return it.isWaitingPR
        case .hold: return it.isHold
        case .belum: return !["berjalan", "menunggu-pr", "review", "revisi", "hold", "selesai", "dibatalkan"].contains(it.status)
        case .selesai: return it.isDone
        case .batal: return it.isCancelled
        }
    }
}

/// Warna prioritas (dipakai widget dan popup detail).
enum AuditPrio {
    static let levels = ["Tinggi", "Sedang", "Rendah"]
    static func color(_ prio: String, comic: Bool) -> Color {
        switch prio.lowercased() {
        case "tinggi": return comic ? Comic.red : Color(hex: 0xFF7A8A)
        case "sedang": return comic ? Comic.yellow : Color(hex: 0xFFC65C)
        case "rendah": return comic ? Comic.cyan : Color(hex: 0x8FD3A8)
        default: return comic ? Comic.ink.opacity(0.3) : Theme.lavender
        }
    }
}

/// Chip status (klasik) / stiker status (komik); dipakai tabel dan popup detail.
struct AuditStatusChip: View {
    @Environment(\.palette) private var p
    let item: AuditItem

    var body: some View {
        // Status berubah: chip lama mengecil + pudar, chip baru muncul (sekali, tidak saat pertama tampil).
        ZStack {
            Group { if p.isComic { comic } else { classic } }
                .id(item.status)
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        }
        .animation(Motion.anim(.spring(response: 0.3, dampingFraction: 0.7)), value: item.status)
    }

    private var classic: some View {
        let (txt, fill): (Text, Color) = switch item.status {
        case "selesai": (Text("✓ selesai"), Color(hex: 0x7BD389, alpha: p.isAnime ? 0.45 : 0.5))
        case "berjalan": (Text("● jalan"), p.accent.opacity(p.isAnime ? 0.6 : 0.45))
        case "menunggu-pr": (Text("⇡ tunggu PR"), StatusColor.waitPR.opacity(p.isAnime ? 0.6 : 0.42))
        case "review": (Text("◐ review"), Color(hex: 0x8AB4FF, alpha: p.isAnime ? 0.5 : 0.55))
        case "revisi": (Text("↻ revisi"), RevisiColor.classic.opacity(p.isAnime ? 0.6 : 0.55))
        case "hold": (Text(Image(systemName: "pause.fill")).font(.system(size: 7.5, weight: .heavy)) + Text(" hold"),
                      StatusColor.hold.opacity(p.isAnime ? 0.5 : 0.6))
        case "dibatalkan": (Text("✖ batal"), Color(hex: 0xC9A3A8, alpha: p.isAnime ? 0.4 : 0.45))
        default: (Text("○ belum"), p.soft)
        }
        return txt.font(Theme.font(10, .bold)).foregroundStyle(p.ink)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(fill))
            .help(StatusColor.label(item.status))
    }

    private var comic: some View {
        let (txt, fill, tilt): (String, Color, Double) = switch item.status {
        case "selesai": ("BERES!", Comic.cyan, -3)
        case "berjalan": ("JALAN!", Comic.red, 2)
        case "menunggu-pr": ("TUNGGU PR", StatusColor.waitPRComic, -2)
        case "review": ("REVIEW", Comic.yellow, -2)
        case "revisi": ("REVISI!", RevisiColor.comic, 3)
        case "hold": ("❚❚ HOLD", StatusColor.holdComic, 2)
        case "dibatalkan": ("BATAL!", Color(hex: 0xBDBDBD), -4)
        default: ("BELUM", Color.white, 0)
        }
        return Text(txt).font(Comic.title(11)).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(item.isRunning || item.isWaitingPR ? .white : Comic.ink)
            .padding(.horizontal, 5)
            .background(fill)
            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
            .rotationEffect(.degrees(tilt))
    }
}

/// Warna status menunggu PR (indigo) dan hold (oranye pucat keabu-abuan), dipakai chip dan popup detail.
enum StatusColor {
    static let waitPR = Color(hex: 0x7C6CF2)
    static let waitPRComic = Color(hex: 0x6A4DE8)
    static let hold = Color(hex: 0xD8B48A)
    static let holdComic = Color(hex: 0xE9D3B4)

    static func label(_ status: String) -> String {
        switch status {
        case "berjalan": return "Berjalan"
        case "menunggu-pr": return "Menunggu PR"
        case "review": return "Review"
        case "revisi": return "Revisi"
        case "hold": return "Hold"
        case "selesai": return "Selesai"
        case "dibatalkan": return "Batal"
        default: return "Belum"
        }
    }
}

/// Warna status revisi (oranye/koral), dipakai chip, kotak "sedang digarap", dan penghitung revisi.
enum RevisiColor {
    static let classic = Color(hex: 0xFF8A5C)
    static let comic = Color(hex: 0xFF8A3D)
}

/// Membaca daftar tugas profil aktif dan memuat ulang otomatis saat file berubah (cek tanggal ubah tiap 2 dtk).
/// Developer = audit.json (audit PM, ditulis `deskctl audit`); profil lain punya file sendiri dengan format sama:
/// tasks-marketing.json, tasks-design.json (`deskctl task …`, mulai kosong). Ganti profil → file ikut berganti.
@MainActor
final class AuditStore: ObservableObject {
    static let fileURL = AppPaths.support.appendingPathComponent("audit.json")

    /// Nama file tugas per profil (sama dengan deskwidgets/core.py `tasks_file`).
    nonisolated static func fileName(_ profile: ProfileKind) -> String {
        profile.isDeveloper ? "audit.json" : "tasks-\(profile.rawValue).json"
    }

    nonisolated static func fileURL(for profile: ProfileKind, in dir: URL = AppPaths.support) -> URL {
        dir.appendingPathComponent(fileName(profile))
    }

    @Published var title = "Audit UI"
    @Published var updatedAt: Date?
    @Published var items: [AuditItem] = []
    @Published var error: String?
    @Published var fileMissing = true
    @Published var now = Date()
    /// Tugas yang sedang dibuka di popup detail (disorot di tabel).
    @Published var selectedId: String?

    private var lastMod: Date?
    private var poller: Timer?
    private var ticks = 0
    /// File yang dibaca: file profil aktif (fileURL(for:)), atau file tetap dari init (uji / --debug). audit-seen.json
    /// hanya ditulis untuk audit.json.
    private(set) var url: URL
    private var profileSub: AnyCancellable?

    init(fileURL: URL? = nil) {
        url = fileURL ?? Self.fileURL(for: ProfileState.shared.kind)
        if fileURL == nil {
            profileSub = ProfileState.shared.$kind.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] p in
                MainActor.assumeIsolated { self?.switchTo(Self.fileURL(for: p)) }
            }
        }
        reloadIfChanged(force: true)
        poller = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.reloadIfChanged()
                self.ticks += 1
                if self.ticks % 15 == 0 { self.now = Date() } // waktu berjalan diperbarui tiap 30 dtk
            }
        }
    }

    /// Baca file lain (profil berganti): data file lama tidak terbawa.
    func switchTo(_ u: URL) {
        guard u != url else { return }
        url = u
        lastMod = nil
        items = []; title = "Audit UI"; updatedAt = nil; error = nil; fileMissing = true; selectedId = nil
        reloadIfChanged(force: true)
    }

    var doneCount: Int { items.filter(\.isDone).count }
    var running: [AuditItem] { items.filter(\.isRunning) }

    func reloadIfChanged(force: Bool = false) {
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard force || mod != lastMod else { return }
        lastMod = mod
        now = Date()
        guard mod != nil, let data = try? Data(contentsOf: url) else {
            fileMissing = true; items = []; error = nil
            return
        }
        fileMissing = false
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            error = "\(url.lastPathComponent) tidak valid"   // pertahankan data terakhir yang valid
            return
        }
        error = nil
        title = Self.str(obj["title"]) ?? "Audit UI"
        updatedAt = CalendarBridge.parseDate(obj["updatedAt"])
        let raw = obj["items"] as? [[String: Any]] ?? []
        items = raw.enumerated().map { i, d in
            AuditItem(
                id: Self.str(d["id"]) ?? "\(i + 1)",
                area: Self.str(d["area"]) ?? "",
                task: Self.str(d["task"]) ?? "(tanpa judul)",
                scale: Self.str(d["scale"]) ?? "",
                priority: Self.str(d["priority"]) ?? "",
                status: (Self.str(d["status"]) ?? "belum").lowercased(),
                estimateMin: ControlWatcher.number(d["estimateMin"]).map { Int($0) },
                startedAt: CalendarBridge.parseDate(d["startedAt"]),
                finishedAt: CalendarBridge.parseDate(d["finishedAt"]),
                pr: Self.str(d["pr"]).flatMap { $0.isEmpty ? nil : $0 },
                note: Self.str(d["note"]).flatMap { $0.isEmpty ? nil : $0 },
                revisions: ControlWatcher.number(d["revisions"]).map { Int($0) } ?? 0,
                revisionStartedAt: CalendarBridge.parseDate(d["revisionStartedAt"]),
                revisionMin: ControlWatcher.number(d["revisionMin"]).map { Int($0) },
                revisionNote: (d["history"] as? [[String: Any]])?
                    .last(where: { Self.str($0["kind"]) == "revisi" })
                    .flatMap { Self.str($0["note"]) }
                    .flatMap { $0.isEmpty ? nil : $0 },
                history: ((d["history"] as? [[String: Any]]) ?? []).compactMap { h in
                    guard let at = CalendarBridge.parseDate(h["at"]), let k = Self.str(h["kind"]) else { return nil }
                    return AuditEvent(at: at, kind: k.lowercased(), note: Self.str(h["note"]).flatMap { $0.isEmpty ? nil : $0 },
                                      to: Self.str(h["to"])?.lowercased())
                },
                createdAt: CalendarBridge.parseDate(d["createdAt"]),
                cancelledAtRaw: CalendarBridge.parseDate(d["cancelledAt"]),
                holdFrom: Self.str(d["holdFrom"])?.lowercased(),
                holdReason: Self.str(d["holdReason"]).flatMap { $0.isEmpty ? nil : $0 },
                heldAt: CalendarBridge.parseDate(d["heldAt"]))
        }
        let seen = url == Self.fileURL ? AuditSeen.firstSeen(ids: items.map(\.id)) : [:]
        for i in items.indices { items[i].firstSeen = seen[items[i].id] }
        DebugLog.write("audit reloaded items=\(items.count)")
    }

    private static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func duration(_ min: Int?) -> String {
        guard let m = min, m > 0 else { return "–" }
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)j" : "\(m / 60)j\(m % 60)"
    }

    func elapsedMin(_ it: AuditItem) -> Int? {
        guard let s = it.isRevision ? (it.revisionStartedAt ?? it.startedAt) : it.startedAt else { return nil }
        return max(0, Int(now.timeIntervalSince(s) / 60))
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "HH.mm"; return f
    }()
}

struct AuditWidget: View {
    @Environment(\.palette) var p
    @ObservedObject var store: AuditStore
    @AppStorage("audit.filter") var filterRaw = AuditFilter.semua.rawValue
    @State var hovered: String?
    /// Bagian "Sedang digarap" dilipat (diingat di UserDefaults).
    @AppStorage("audit.runningCollapsed") var runningCollapsed = false
    @ObservedObject var day = DaySelection.shared
    /// Di luar profil developer: mode manual (TaskManual.swift), tanpa kolom/tombol PR dan PM.
    @Environment(\.profile) var profile
    @State var newTask = ""
    @State var newPrio = "Sedang"
    @State var confirmDelete: String?
    /// Kategori tugas baru (mode manual; ProfileKind.taskCategories).
    @State var newCategory = ""
    /// Lebar isi kartu (diukur), untuk memilih kolom / tata letak yang muat.
    @State var contentWidth: CGFloat = 0

    var manual: Bool { !profile.isDeveloper }

    /// Kolom tabel developer yang muat di lebar ini: lebar ≥ 470 semua kolom; di bawahnya Area dan Est
    /// disembunyikan; di bawah 400 PR pindah ke bawah judul tugas.
    var showAreaEst: Bool { contentWidth == 0 || contentWidth >= 470 }
    var showPRColumn: Bool { contentWidth == 0 || contentWidth >= 400 }
    /// Statistik prioritas ditumpuk bila tiap kolom akan lebih sempit dari ~130 pt.
    var stackPrio: Bool { contentWidth > 0 && contentWidth < CGFloat(prioStats.count) * 130 }
    /// Kotak input tugas baru dua baris bila sempit.
    var narrowInput: Bool { contentWidth > 0 && contentWidth < 400 }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var filter: AuditFilter { AuditFilter(rawValue: filterRaw) ?? .semua }
    /// Tugas untuk tanggal yang dipilih (lihat AuditStore.items(on:)).
    var dayItems: [AuditItem] { store.items(on: day.day) }
    /// Urut menurut status (lihat `statusRank`), lalu urutan di audit.json.
    var shownItems: [AuditItem] {
        dayItems.enumerated().filter { filter.matches($0.element) }
            .sorted { ($0.element.statusRank, $0.offset) < ($1.element.statusRank, $1.offset) }
            .map(\.element)
    }
    func count(_ f: AuditFilter) -> Int { dayItems.filter(f.matches).count }
    var dayDone: Int { dayItems.filter(\.isDone).count }
    var dayCancelled: Int { dayItems.filter(\.isCancelled).count }
    /// Chip filter yang tampil: "Menunggu PR", "Hold", dan "Batal" hanya kalau ada itemnya.
    var filterCases: [AuditFilter] { AuditFilter.allCases.filter { !$0.optional || count($0) > 0 || filter == $0 } }
    var doneLabel: String { "\(dayDone)/\(dayItems.count) selesai" + (dayCancelled > 0 ? " · \(dayCancelled) batal" : "") }
    /// Kotak "sedang digarap" hanya di tampilan hari ini.
    var runningShown: [AuditItem] { day.isToday ? store.running : [] }

    /// Lebih dari 2 tugas sedang digarap → baris ringkas satu per item (scroll internal), bukan kartu besar.
    var runningCompact: Bool { runningShown.count > 2 }

    var runningSummary: String {
        let n = runningShown.count
        let longest = runningShown.compactMap { store.elapsedMin($0) }.max()
        return "\(n) sedang digarap" + (longest.map { " · terlama \($0 == 0 ? "<1m" : AuditStore.duration($0))" } ?? "")
    }

    /// Header lipat + isi bagian "Sedang digarap" (klasik & komik).
    @ViewBuilder
    var runningSection: some View {
        if !runningShown.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: { withAnimation(.easeOut(duration: 0.15)) { runningCollapsed.toggle() } }) {
                    HStack(spacing: 5) {
                        Text(runningCollapsed ? "▸" : "▾")
                        Text(runningCollapsed ? runningSummary : "Sedang digarap (\(runningShown.count))")
                        Spacer(minLength: 0)
                    }
                    .font(p.isComic ? Comic.title(12) : Theme.font(11, .bold))
                    .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help(runningCollapsed ? "Tampilkan tugas yang sedang digarap" : "Lipat bagian ini")
                if !runningCollapsed {
                    if runningCompact {
                        ScrollView(.vertical) {
                            VStack(spacing: 3) {
                                ForEach(runningShown) { it in interactive(it, runningLine(it)) }
                            }
                        }
                        .scrollIndicators(.never)
                        .frame(height: min(CGFloat(runningShown.count), 3.5) * 25)
                    } else if p.isComic {
                        ForEach(runningShown) { it in interactive(it, comicRunning(it)) }
                    } else {
                        ForEach(runningShown) { it in interactive(it, runningClassic(it)) }
                    }
                }
            }
        }
    }

    /// Baris ringkas: stiker kecil + #id + judul + waktu berjalan + PR.
    func runningLine(_ it: AuditItem) -> some View {
        let lit = hovered == it.id || store.selectedId == it.id
        let e = store.elapsedMin(it).map { $0 == 0 ? "<1m" : AuditStore.duration($0) } ?? "–"
        let tint = it.isRevision ? RevisiColor.classic : p.accent
        return HStack(spacing: 6) {
            if p.isComic {
                Text(it.isRevision ? "REVISI" : "JALAN").font(Comic.title(10)).foregroundStyle(.white)
                    .padding(.horizontal, 4).background(it.isRevision ? RevisiColor.comic : Comic.red)
                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.3))
                Text("#\(it.id) \(it.task)").font(Comic.handBold(11.5)).foregroundStyle(Comic.ink).lineLimit(1)
                Spacer(minLength: 2)
                Text(e.uppercased()).font(Comic.title(11)).foregroundStyle(Comic.ink.opacity(0.75)).fixedSize()
            } else {
                Text(it.isRevision ? "↻" : "▶︎").font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 16, height: 16).background(Circle().fill(tint))
                Text("#\(it.id) \(it.task)").font(Theme.font(11, .semibold)).foregroundStyle(p.ink).lineLimit(1)
                Spacer(minLength: 2)
                Text(e).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).monospacedDigit().fixedSize()
            }
            PRChips(pr: it.pr, inline: true)
        }
        .padding(.horizontal, 7).frame(height: 22)
        .background {
            if p.isComic {
                Rectangle().fill(it.isRevision ? Color(hex: 0xFFD3B0) : Comic.yellow.opacity(lit ? 1 : 0.75))
                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: lit ? 2.2 : 1.5))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity((p.isAnime ? 0.26 : 0.16) + (lit ? 0.1 : 0)))
            }
        }
    }

    /// Label kecil di bawah judul tugas: lanjutan dari hari lain / status perkiraan.
    func dayTag(_ it: AuditItem) -> String? {
        var t: [String] = []
        if let c = it.carriedFrom { t.append("dari \(DaySelection.shortFmt.string(from: c))") }
        if it.statusApprox { t.append("≈ status sekarang") }
        return t.isEmpty ? nil : t.joined(separator: " · ")
    }

    /// (label, selesai, total) per prioritas yang ada di daftar.
    var prioStats: [(String, Int, Int)] {
        AuditPrio.levels.compactMap { lv in
            let all = dayItems.filter { $0.priority.lowercased() == lv.lowercased() }
            return all.isEmpty ? nil : (lv, all.filter(\.isDone).count, all.count)
        }
    }

    func openDetail(_ it: AuditItem) { AuditDetail.shared.open(it.id) }

    /// Klik membuka popup detail; hover menyorot baris dan mengganti kursor menjadi tangan.
    func interactive<V: View>(_ it: AuditItem, _ v: V) -> some View {
        v.contentShape(Rectangle())
            .onTapGesture { openDetail(it) }
            .background(HoverTracker { inside in
                withAnimation(Motion.anim(Motion.hover)) {
                    if inside { hovered = it.id } else if hovered == it.id { hovered = nil }
                }
            })
    }

    // MARK: Klasik (Pastel / Anime)

    var classicBody: some View {
        WidgetCard(emoji: profile.taskEmoji(anime: p.isAnime), title: displayTitle, accent: p.accent) {
            VStack(alignment: .leading, spacing: 8) {
                if manual {
                    manualClassic
                } else if store.fileMissing {
                    emptyClassic
                } else {
                    progressClassic
                    runningSection
                    filterClassic
                    headerClassic
                    ScrollView(.vertical) {
                        VStack(spacing: 4) {
                            ForEach(shownItems) { it in interactive(it, rowClassic(it)) }
                            if shownItems.isEmpty {
                                Text(dayItems.isEmpty ? (day.day > day.today ? "Belum ada task untuk tanggal ini"
                                                                              : "Tidak ada tugas di \(day.label().lowercased())")
                                                      : "Tidak ada tugas \(filter.label.lowercased())")
                                    .font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft).padding(.top, 12)
                            }
                        }
                        .padding(.bottom, 28)   // baris terakhir tetap utuh saat di-scroll ke bawah
                    }
                    .scrollIndicators(.never)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .measureWidth($contentWidth)
        }
    }

    private var emptyClassic: some View {
        VStack(spacing: 6) {
            Spacer()
            Text(p.emptyEmoji).font(.system(size: 36))
            Text("Belum ada daftar audit").font(Theme.font(14, .semibold)).foregroundStyle(p.ink)
            Text("deskctl audit init <file.json>").font(.system(size: 11, design: .monospaced)).foregroundStyle(p.inkSoft)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    var progressClassic: some View {
        let total = max(dayItems.count, 1)
        let frac = Double(dayDone) / Double(total)
        let done = Text(doneLabel)
            .font(Theme.font(12, .bold)).foregroundStyle(p.ink).lineLimit(1).fixedSize()
            .help(store.updatedAt.map { "\(store.url.lastPathComponent) diperbarui \(AuditStore.timeFmt.string(from: $0))" } ?? "")
        return VStack(alignment: .leading, spacing: 4) {
            // Lebar: navigasi tanggal | ringkasan di satu baris; sempit: ringkasan turun ke baris berikutnya.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    DayNavBar(day: day).fixedSize()
                    errorText
                    Spacer(minLength: 4)
                    done
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) { DayNavBar(day: day).fixedSize(); Spacer(minLength: 0) }
                    HStack(spacing: 6) { done; errorText; Spacer(minLength: 0) }
                }
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.soft)
                    Capsule().fill(LinearGradient(colors: p.ringColors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(8, g.size.width * frac))
                }
            }
            .frame(height: 7)
            if !prioStats.isEmpty {
                let layout = stackPrio ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    ForEach(prioStats, id: \.0) { lv, done, all in
                        HStack(spacing: 4) {
                            Circle().fill(AuditPrio.color(lv, comic: false)).frame(width: 6, height: 6)
                            Text("\(lv) \(done)/\(all)").font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft)
                                .monospacedDigit().lineLimit(1).fixedSize()
                                .frame(minWidth: stackPrio ? 82 : 0, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(p.soft)
                                    Capsule().fill(AuditPrio.color(lv, comic: false))
                                        .frame(width: g.size.width * Double(done) / Double(max(all, 1)))
                                }
                            }
                            .frame(height: 4)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.top, 1)
            }
        }
    }

    @ViewBuilder var errorText: some View {
        if let e = store.error {
            Text("⚠︎ \(e)").font(Theme.font(10, .semibold)).foregroundStyle(p.accent).lineLimit(1).truncationMode(.tail)
                .layoutPriority(-1)
        }
    }

    /// Chip filter: satu baris per chip (tidak pernah dipecah), melipat utuh ke baris berikut bila tidak muat.
    var filterClassic: some View {
        FlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(filterCases, id: \.self) { f in
                let sel = filter == f
                Button(action: { filterRaw = f.rawValue }) {
                    HStack(spacing: 4) {
                        Text(f.label)
                        Text("\(count(f))").font(Theme.font(9.5, .heavy)).monospacedDigit()
                            .padding(.horizontal, 4).padding(.vertical, 0.5)
                            .background(Capsule().fill(sel ? Color.white.opacity(0.3) : p.rowFill))
                    }
                    .font(Theme.font(10.5, .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(sel ? Color.white : p.ink)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(sel ? p.accent : p.soft))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help(f.help)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runningClassic(_ it: AuditItem) -> some View {
        let tint = it.isRevision ? RevisiColor.classic : p.accent
        let lit = hovered == it.id || store.selectedId == it.id
        return HStack(spacing: 8) {
            Text(it.isRevision ? "↻" : "▶︎").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Circle().fill(tint))
            VStack(alignment: .leading, spacing: 1) {
                Text("#\(it.id) \(it.task)").font(Theme.font(12, .bold)).foregroundStyle(p.ink).lineLimit(1)
                Text(runningDetail(it)).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).lineLimit(1)
            }
            Spacer(minLength: 0)
            PRChips(pr: it.pr, inline: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tint.opacity((p.isAnime ? 0.28 : 0.18) + (lit ? 0.12 : 0))))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(tint.opacity(lit ? 0.9 : 0.5), lineWidth: store.selectedId == it.id ? 2 : 1))
    }

    func runningDetail(_ it: AuditItem) -> String {
        var parts: [String] = []
        let e = store.elapsedMin(it).map { $0 == 0 ? "<1m" : AuditStore.duration($0) }
        if it.isRevision {
            parts.append("revisi" + (it.revisions > 1 ? " ke-\(it.revisions)" : "") + (e.map { " " + $0 } ?? ""))
            if let m = it.revisionMin { parts.append("target \(AuditStore.duration(m))") }
            if let s = it.revisionStartedAt { parts.append("mulai \(AuditStore.timeFmt.string(from: s))") }
            if let n = it.revisionNote { parts.append(n) }
        } else {
            if let e { parts.append("berjalan " + e) }
            if let est = it.estimateMin { parts.append("estimasi \(AuditStore.duration(est))") }
            if let s = it.startedAt { parts.append("mulai \(AuditStore.timeFmt.string(from: s))") }
        }
        return parts.joined(separator: " · ")
    }

    /// Detail kecil di bawah judul tugas; "↻N" diwarnai kalau tugas direvisi lebih dari sekali.
    func extraText(_ it: AuditItem, revColor: Color) -> Text? {
        let prText = AuditDetail.prNumbers(it.pr).isEmpty ? it.pr.map { "PR \($0)" } : nil   // nomor PR tampil sebagai chip
        let hold = it.isHold ? "⏸︎ " + (it.holdNote ?? "hold") : nil
        let extra = [hold, it.scale.isEmpty ? nil : it.scale, prText, it.note].compactMap { $0 }
        let rev: Text? = it.revisions > 1 ? Text("↻\(it.revisions)").foregroundStyle(revColor).bold() : nil
        switch (rev, extra.isEmpty) {
        case (nil, true): return nil
        case (nil, false): return Text(extra.joined(separator: " · "))
        case (let r?, true): return r
        case (let r?, false): return r + Text(" · " + extra.joined(separator: " · "))
        }
    }

    private enum Col {
        static let num: CGFloat = 24, area: CGFloat = 54, prio: CGFloat = 48, est: CGFloat = 30, pr: CGFloat = 58, status: CGFloat = 76
    }

    private var headerClassic: some View {
        HStack(spacing: 6) {
            Text("#").frame(width: Col.num, alignment: .leading)
            if showAreaEst { Text("Area").frame(width: Col.area, alignment: .leading) }
            Text("Tugas").frame(maxWidth: .infinity, alignment: .leading)
            Text("Prio").frame(width: Col.prio, alignment: .leading)
            if showAreaEst { Text("Est").frame(width: Col.est, alignment: .trailing) }
            if showPRColumn { Text("PR").frame(width: Col.pr, alignment: .leading) }
            Text("Status").frame(width: Col.status, alignment: .leading)
        }
        .font(Theme.font(10, .bold))
        .foregroundStyle(p.inkSoft)
        .padding(.horizontal, 8)
    }

    func rowFill(_ it: AuditItem) -> Color {
        if store.selectedId == it.id { return p.accent.opacity(p.isAnime ? 0.42 : 0.3) }
        let hover = hovered == it.id
        if it.isRunning {
            return (it.isRevision ? RevisiColor.classic : p.accent).opacity((p.isAnime ? 0.28 : 0.2) + (hover ? 0.1 : 0))
        }
        return hover ? p.accent.opacity(p.isAnime ? 0.2 : 0.13) : p.rowFill
    }

    private func rowClassic(_ it: AuditItem) -> some View {
        let selected = store.selectedId == it.id
        return HStack(alignment: .top, spacing: 6) {
            Text(it.id).font(Theme.font(11, .bold)).foregroundStyle(p.ink).frame(width: Col.num, alignment: .leading)
            if showAreaEst {
                Text(it.area).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft)
                    .lineLimit(it.area.contains(" ") ? 2 : 1).minimumScaleFactor(0.6)
                    .frame(width: Col.area, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(it.task).font(Theme.font(11, .medium)).foregroundStyle(p.ink).lineLimit(3)
                    .strikethrough(it.isCancelled, color: p.inkSoft)
                if !showAreaEst {
                    let meta = [it.area.isEmpty ? nil : it.area, it.estimateMin.map { "est \(AuditStore.duration($0))" }].compactMap { $0 }
                    if !meta.isEmpty {
                        Text(meta.joined(separator: " · ")).font(Theme.font(9.5, .semibold)).foregroundStyle(p.inkSoft).lineLimit(1)
                    }
                }
                if !showPRColumn, it.pr != nil { PRChips(pr: it.pr, inline: true) }
                if let tag = dayTag(it) {
                    Text(tag).font(Theme.font(9, .bold)).foregroundStyle(p.accent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(p.accent.opacity(p.isAnime ? 0.22 : 0.12)))
                }
                if let extra = extraText(it, revColor: RevisiColor.classic) {
                    extra.font(Theme.font(9.5)).foregroundStyle(p.inkSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 3) {
                Circle().fill(prioColor(it.priority)).frame(width: 7, height: 7)
                Text(it.priority).font(Theme.font(10, .semibold)).foregroundStyle(p.ink).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: Col.prio, alignment: .leading)
            if showAreaEst {
                Text(AuditStore.duration(it.estimateMin)).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft)
                    .monospacedDigit().frame(width: Col.est, alignment: .trailing)
            }
            if showPRColumn { PRChips(pr: it.pr).frame(width: Col.pr, alignment: .leading) }
            VStack(alignment: .leading, spacing: 2) {
                AuditStatusChip(item: it)
                ConflictChip(item: it)
            }
            .frame(width: Col.status, alignment: .leading)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(rowFill(it)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(p.accent.opacity(selected ? 0.85 : 0), lineWidth: 1.5))
        .opacity((it.isClosed || it.isHold) && !selected && hovered != it.id ? (it.isCancelled ? 0.5 : 0.6) : 1)
    }

    func prioColor(_ prio: String) -> Color { AuditPrio.color(prio, comic: p.isComic) }
}

// MARK: - Komik: panel papan tugas dengan tabel bergaris tebal dan stiker status.
extension AuditWidget {
    var comicBody: some View {
        ComicPanel(caption: displayTitle, captionColor: Comic.red, tilt: -0.6,
                   trailing: store.fileMissing && !manual ? nil : "\(dayDone)/\(dayItems.count) beres!" + (dayCancelled > 0 ? " · \(dayCancelled) batal" : "")) {
            if manual {
                manualComic
            } else if store.fileMissing {
                VStack {
                    Spacer()
                    Text("BELUM ADA MISI!").font(Comic.title(24)).foregroundStyle(Comic.ink)
                    Text("deskctl audit init <file.json>").font(Comic.hand(12)).foregroundStyle(Comic.ink.opacity(0.7))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    DayNavBar(day: day)
                    comicProgress
                    runningSection
                    comicFilter
                    comicTable
                }
                .measureWidth($contentWidth)
            }
        }
    }

    var comicProgress: some View {
        let n = max(dayItems.count, 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                ForEach(0..<n, id: \.self) { i in
                    Rectangle()
                        .fill(i < dayDone ? Comic.red : (i < dayDone + dayCancelled ? Color(hex: 0xBDBDBD) : .white))
                        .frame(height: 10)
                        .overlay(Rectangle().stroke(Comic.ink, lineWidth: 1.5))
                }
            }
            if !prioStats.isEmpty {
                let layout = stackPrio ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    ForEach(prioStats, id: \.0) { lv, done, all in
                        HStack(spacing: 4) {
                            Text("\(lv.uppercased()) \(done)/\(all)").font(Comic.title(11)).foregroundStyle(Comic.ink).lineLimit(1).fixedSize()
                                .frame(minWidth: stackPrio ? 90 : 0, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(.white)
                                    Rectangle().fill(AuditPrio.color(lv, comic: true))
                                        .frame(width: g.size.width * Double(done) / Double(max(all, 1)))
                                }
                                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                            }
                            .frame(height: 7)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    var comicFilter: some View {
        FlowLayout(spacing: 7, lineSpacing: 6) {
            ForEach(filterCases, id: \.self) { f in
                let sel = filter == f
                Button(action: { filterRaw = f.rawValue }) {
                    Text("\(f.label.uppercased()) \(count(f))")
                        .font(Comic.title(12))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(sel ? .white : Comic.ink)
                        .padding(.horizontal, 6).padding(.vertical, 0.5)
                        .background(sel ? Comic.red : .white)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                        .background(Rectangle().fill(Comic.ink).offset(x: sel ? 0 : 2, y: sel ? 0 : 2))
                        .offset(x: sel ? 2 : 0, y: sel ? 2 : 0)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help(f.help)
            }
        }
        .padding(.trailing, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comicRunning(_ it: AuditItem) -> some View {
        let lit = hovered == it.id || store.selectedId == it.id
        return HStack(spacing: 8) {
            Text(it.isRevision ? "REVISI!" : "SEDANG DIGARAP!")
                .font(Comic.title(13)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(it.isRevision ? RevisiColor.comic : Comic.red)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                .rotationEffect(.degrees(-3))
            VStack(alignment: .leading, spacing: 0) {
                Text("#\(it.id) \(it.task)").font(Comic.handBold(12)).foregroundStyle(Comic.ink).lineLimit(1)
                Text(runningDetail(it).uppercased()).font(Comic.bold(11)).foregroundStyle(Comic.ink.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength: 0)
            PRChips(pr: it.pr, inline: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(it.isRevision ? Color(hex: 0xFFD3B0) : Comic.yellow)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: lit ? 3.5 : 2.5))
        .background(Rectangle().fill(Comic.ink).offset(x: 4, y: 4))
        .padding(.trailing, 4)
    }

    private var comicTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("#").frame(width: 24, alignment: .leading)
                if showAreaEst { Text("AREA").frame(width: 54, alignment: .leading) }
                Text("TUGAS").frame(maxWidth: .infinity, alignment: .leading)
                Text("PRIO").frame(width: 50, alignment: .leading)
                if showAreaEst { Text("EST").frame(width: 30, alignment: .trailing) }
                if showPRColumn { Text("PR").frame(width: 58, alignment: .leading) }
                Text("STATUS").frame(width: 64, alignment: .center)
            }
            .font(Comic.title(12))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Comic.ink)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    ForEach(shownItems) { it in interactive(it, comicRow(it)) }
                    if shownItems.isEmpty {
                        Text(dayItems.isEmpty ? (day.day > day.today ? "BELUM ADA TASK UNTUK TANGGAL INI"
                                                                      : "KOSONG! TIDAK ADA TUGAS \(day.label().uppercased())")
                                              : "KOSONG! TIDAK ADA TUGAS \(filter.label.uppercased())")
                            .font(Comic.title(13)).foregroundStyle(Comic.ink.opacity(0.6)).padding(.vertical, 12)
                    }
                }
                .padding(.bottom, 32)   // baris terakhir tetap utuh di dalam bingkai panel komik
            }
            .scrollIndicators(.never)
        }
        .background(Color.white)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
    }

    func comicRowFill(_ it: AuditItem) -> Color {
        if store.selectedId == it.id { return Comic.cyan.opacity(0.45) }
        if hovered == it.id { return Comic.yellow.opacity(0.4) }
        return it.isRevision ? RevisiColor.comic.opacity(0.3) : it.isRunning ? Comic.yellow.opacity(0.7) : Color.clear
    }

    private func comicRow(_ it: AuditItem) -> some View {
        let selected = store.selectedId == it.id
        return HStack(alignment: .top, spacing: 6) {
            Text(it.id).font(Comic.title(14))
                .foregroundStyle(it.isRevision ? RevisiColor.comic : it.isRunning ? Comic.red : Comic.ink)
                .frame(width: 24, alignment: .leading)
            if showAreaEst {
                Text(it.area.uppercased()).font(Comic.bold(11)).foregroundStyle(Comic.ink)
                    .lineLimit(it.area.contains(" ") ? 2 : 1).minimumScaleFactor(0.6)
                    .frame(width: 54, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(it.task).font(Comic.hand(11)).foregroundStyle(Comic.ink).lineLimit(3)
                    .strikethrough(it.isCancelled, color: Comic.ink)
                if !showAreaEst {
                    let meta = [it.area.isEmpty ? nil : it.area.uppercased(), it.estimateMin.map { "EST \(AuditStore.duration($0).uppercased())" }].compactMap { $0 }
                    if !meta.isEmpty {
                        Text(meta.joined(separator: " · ")).font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.6)).lineLimit(1)
                    }
                }
                if !showPRColumn, it.pr != nil { PRChips(pr: it.pr, inline: true) }
                if let tag = dayTag(it) {
                    Text(tag.uppercased()).font(Comic.title(10)).foregroundStyle(Comic.ink)
                        .padding(.horizontal, 3).background(Comic.cyan.opacity(0.5))
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1))
                }
                if let extra = extraText(it, revColor: RevisiColor.comic) {
                    extra.font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.6)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(it.priority.uppercased()).font(Comic.title(10)).foregroundStyle(Comic.ink).lineLimit(1)
                .padding(.horizontal, 3)
                .background(prioColor(it.priority))
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                .frame(width: 50, alignment: .leading)
            if showAreaEst {
                Text(AuditStore.duration(it.estimateMin)).font(Comic.bold(12)).foregroundStyle(Comic.ink)
                    .frame(width: 30, alignment: .trailing)
            }
            if showPRColumn { PRChips(pr: it.pr).frame(width: 58, alignment: .leading).clipped() }
            VStack(spacing: 3) {
                AuditStatusChip(item: it)
                ConflictChip(item: it)
            }
            .frame(width: 64)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(comicRowFill(it))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Comic.ink.opacity(0.35)), alignment: .bottom)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: selected ? 2 : 0))
        .opacity((it.isClosed || it.isHold) && !selected && hovered != it.id ? (it.isCancelled ? 0.45 : 0.55) : 1)
    }
}
