import SwiftUI
import AppKit

// MARK: - Profil (config.json `profile.name`)
//
// Profil menentukan set widget, layout default, dan apakah app terhubung ke sesi PM/AI:
// - developer : seperti sebelumnya (Audit diisi PM lewat deskctl, Prompt, popup PM/agent, herdr, emulator, cek PR)
//               + Alat Dev (Xcode / Android Studio / VS Code / Terminal / GitHub, PR terbuka milik pengguna, repo).
// - marketing : Tugas (mode manual, kategori Konten/Iklan/Laporan), Kalender, Jadwal, Catatan, Timer, Tautan Cepat,
//               Target/KPI, Palet + Kanal Marketing (Meta Ads, Analytics, Instagram, TikTok, Canva, kalender konten).
// - design    : Tugas (mode manual, kategori Desain/Review/Handoff), Catatan, Timer, Palet Warna, Moodboard, Tautan
//               + Alat Desain (Figma / FigCraft / Photoshop…, file terbaru, ambil warna layar ke Palet).
// Widget alat profil (devtools / designtools / channels) default nyala di profilnya; lihat WidgetID.profileTools.
// Di luar developer tidak ada Prompt/herdr/emulator/popup PM/agent/cek konflik PR, dan watcher-nya berhenti.
// Ganti dari menu bar (Profil) atau `deskctl config set profile.name marketing`; app mengikuti tanpa restart.

enum ProfileKind: String, CaseIterable, Sendable {
    case developer, marketing, design

    /// Nama di config (tanpa beda huruf besar-kecil, "desain" diterima); kosong / tak dikenal → developer.
    static func parse(_ s: String?) -> ProfileKind {
        switch (s ?? "").lowercased() {
        case "marketing", "pemasaran": return .marketing
        case "design", "desain", "designer": return .design
        default: return .developer
        }
    }

    var isDeveloper: Bool { self == .developer }

    var title: String {
        switch self {
        case .developer: return "Developer"
        case .marketing: return "Marketing"
        case .design: return "Desain"
        }
    }

    var menuTitle: String {
        switch self {
        case .developer: return "Developer 💻"
        case .marketing: return "Marketing 📣"
        case .design: return "Desain 🎨"
        }
    }

    /// Widget yang bisa diaktifkan di profil ini (urutan = urutan menu). Tiap profil punya set sendiri: marketing
    /// tanpa Moodboard, desain tanpa Target/KPI, dan masing-masing widget alatnya (`tool`) di akhir. Rencana Ide ada
    /// di semua profil (default nyala lewat `widgets.disabled`, lihat WidgetID.defaultOn).
    var available: [String] {
        switch self {
        case .developer: return WidgetID.all + ["ideas", tool]
        case .marketing: return WidgetID.common + ["links", "kpi", "palette", "ideas", tool]
        case .design: return WidgetID.common + ["palette", "moodboard", "links", "ideas", tool]
        }
    }

    /// Widget alat khusus profil ini (default nyala, lihat WidgetID.profileTools).
    var tool: String {
        switch self {
        case .developer: return "devtools"
        case .marketing: return "channels"
        case .design: return "designtools"
        }
    }

    /// Kategori tugas mode manual (disimpan di field `area`); developer: kosong (area dari PM).
    var taskCategories: [String] {
        switch self {
        case .developer: return []
        case .marketing: return ["Konten", "Iklan", "Laporan"]
        case .design: return ["Desain", "Review", "Handoff"]
        }
    }

    /// Preset menit Timer.
    var timerPresets: [Int] {
        switch self {
        case .developer: return [5, 15, 25]
        case .marketing: return [15, 30, 45]
        case .design: return [25, 50, 90]
        }
    }

    /// Kata di bawah angka timer saat berjalan.
    var timerFocusWord: String {
        switch self {
        case .developer: return "fokus ✦"
        case .marketing: return "eksekusi ✦"
        case .design: return "sesi desain ✦"
        }
    }

    /// Emoji kartu Tugas (Pastel / Anime) dan judul bawaan.
    func taskEmoji(anime: Bool) -> String {
        switch self {
        case .developer: return anime ? "🏮" : "📋"
        case .marketing: return "📣"
        case .design: return "🎨"
        }
    }

    var taskTitle: String {
        switch self {
        case .developer: return "Audit UI"
        case .marketing: return "Tugas Marketing"
        case .design: return "Tugas Desain"
        }
    }

    /// Judul widget Catatan per profil.
    var notesTitle: String {
        switch self {
        case .developer: return "Catatan"
        case .marketing: return "Ide & Catatan"
        case .design: return "Catatan Desain"
        }
    }

    /// Widget aktif bawaan profil (dipakai selama `widgets.byProfile.<nama>` belum diatur).
    var defaultWidgets: [String] {
        switch self {
        case .developer: return AppConfig.newInstallWidgets
        case .marketing: return ["audit", "calendar", "schedule", "timer", "notes", "links", "kpi"]
        case .design: return ["audit", "timer", "notes", "palette", "moodboard"]
        }
    }
}

private struct ProfileKey: EnvironmentKey { static let defaultValue = ProfileKind.developer }
extension EnvironmentValues {
    var profile: ProfileKind {
        get { self[ProfileKey.self] }
        set { self[ProfileKey.self] = newValue }
    }
}

/// Profil yang sedang diterapkan app (diisi AppDelegate dari config.json).
@MainActor
final class ProfileState: ObservableObject {
    static let shared = ProfileState()
    @Published var kind: ProfileKind = AppConfig.shared.value.profile
}

/// Menyuntikkan profil aktif ke widget; berubah langsung saat profil diganti.
struct ProfiledRoot<Content: View>: View {
    @ObservedObject var state = ProfileState.shared
    let content: Content
    var body: some View {
        content.environment(\.profile, state.kind)
    }
}

// MARK: - Layout default per profil

extension Layouts {
    // Marketing (Pastel & Anime): Kalender + Jadwal + Rencana Ide | Timer + Catatan | Tugas + Target | Kanal Marketing
    // + Tautan (+ Palet opsional).
    static let marketingClassic: [WidgetSpec] = [
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 300, height: 320), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 300, height: 256), defaultTopLeft: NSPoint(x: 24, y: 354)),
        WidgetSpec(id: "ideas", cardSize: NSSize(width: 300, height: 230), defaultTopLeft: NSPoint(x: 24, y: 624)),
        WidgetSpec(id: "timer", cardSize: NSSize(width: 280, height: 320), defaultTopLeft: NSPoint(x: 340, y: 18)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 280, height: 500), defaultTopLeft: NSPoint(x: 340, y: 354)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 460, height: 500), defaultTopLeft: NSPoint(x: 636, y: 18)),
        WidgetSpec(id: "kpi", cardSize: NSSize(width: 460, height: 320), defaultTopLeft: NSPoint(x: 636, y: 534)),
        WidgetSpec(id: "channels", cardSize: NSSize(width: 340, height: 430), defaultTopLeft: NSPoint(x: 1112, y: 18)),
        WidgetSpec(id: "links", cardSize: NSSize(width: 340, height: 230), defaultTopLeft: NSPoint(x: 1112, y: 464)),
        WidgetSpec(id: "palette", cardSize: NSSize(width: 340, height: 144), defaultTopLeft: NSPoint(x: 1112, y: 710)),
    ]

    static let marketingComic: [WidgetSpec] = [
        WidgetSpec(id: "timer", cardSize: NSSize(width: 250, height: 300), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 330, height: 300), defaultTopLeft: NSPoint(x: 288, y: 18)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 594, height: 220), defaultTopLeft: NSPoint(x: 24, y: 332)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 290, height: 250), defaultTopLeft: NSPoint(x: 24, y: 566)),
        WidgetSpec(id: "ideas", cardSize: NSSize(width: 290, height: 250), defaultTopLeft: NSPoint(x: 328, y: 566)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 500, height: 480), defaultTopLeft: NSPoint(x: 632, y: 18)),
        WidgetSpec(id: "kpi", cardSize: NSSize(width: 500, height: 304), defaultTopLeft: NSPoint(x: 632, y: 512)),
        WidgetSpec(id: "channels", cardSize: NSSize(width: 300, height: 420), defaultTopLeft: NSPoint(x: 1146, y: 18)),
        WidgetSpec(id: "links", cardSize: NSSize(width: 300, height: 200), defaultTopLeft: NSPoint(x: 1146, y: 452)),
        WidgetSpec(id: "palette", cardSize: NSSize(width: 300, height: 150), defaultTopLeft: NSPoint(x: 1146, y: 666)),
    ]

    // Desain (Pastel & Anime): Timer + Catatan + Rencana Ide | Tugas + Palet | Alat Desain + Moodboard | Tautan +
    // Kalender + Jadwal.
    static let designClassic: [WidgetSpec] = [
        WidgetSpec(id: "timer", cardSize: NSSize(width: 280, height: 320), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 280, height: 256), defaultTopLeft: NSPoint(x: 24, y: 354)),
        WidgetSpec(id: "ideas", cardSize: NSSize(width: 280, height: 230), defaultTopLeft: NSPoint(x: 24, y: 624)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 440, height: 460), defaultTopLeft: NSPoint(x: 320, y: 18)),
        WidgetSpec(id: "palette", cardSize: NSSize(width: 440, height: 360), defaultTopLeft: NSPoint(x: 320, y: 494)),
        WidgetSpec(id: "designtools", cardSize: NSSize(width: 340, height: 440), defaultTopLeft: NSPoint(x: 776, y: 18)),
        WidgetSpec(id: "moodboard", cardSize: NSSize(width: 340, height: 380), defaultTopLeft: NSPoint(x: 776, y: 474)),
        WidgetSpec(id: "links", cardSize: NSSize(width: 320, height: 320), defaultTopLeft: NSPoint(x: 1132, y: 18)),
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 320, height: 280), defaultTopLeft: NSPoint(x: 1132, y: 354)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 320, height: 206), defaultTopLeft: NSPoint(x: 1132, y: 648)),
    ]

    static let designComic: [WidgetSpec] = [
        WidgetSpec(id: "timer", cardSize: NSSize(width: 250, height: 300), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 330, height: 300), defaultTopLeft: NSPoint(x: 288, y: 18)),
        WidgetSpec(id: "palette", cardSize: NSSize(width: 290, height: 250), defaultTopLeft: NSPoint(x: 24, y: 332)),
        WidgetSpec(id: "ideas", cardSize: NSSize(width: 290, height: 250), defaultTopLeft: NSPoint(x: 328, y: 332)),
        WidgetSpec(id: "designtools", cardSize: NSSize(width: 594, height: 220), defaultTopLeft: NSPoint(x: 24, y: 596)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 500, height: 440), defaultTopLeft: NSPoint(x: 632, y: 18)),
        WidgetSpec(id: "moodboard", cardSize: NSSize(width: 500, height: 344), defaultTopLeft: NSPoint(x: 632, y: 472)),
        WidgetSpec(id: "links", cardSize: NSSize(width: 300, height: 300), defaultTopLeft: NSPoint(x: 1146, y: 18)),
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 300, height: 300), defaultTopLeft: NSPoint(x: 1146, y: 332)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 300, height: 170), defaultTopLeft: NSPoint(x: 1146, y: 646)),
    ]

    // Alat Dev di profil developer: kolom kanan di bawah Emulator (tabel developer lain tidak berubah).
    static let devToolsClassic = WidgetSpec(id: "devtools", cardSize: NSSize(width: 256, height: 250), defaultTopLeft: NSPoint(x: 1196, y: 652))
    static let devToolsComic = WidgetSpec(id: "devtools", cardSize: NSSize(width: 204, height: 360), defaultTopLeft: NSPoint(x: 1256, y: 537))
    // Rencana Ide di profil developer: layar developer sudah penuh, jadi kartu ini memakai bagian bawah kolom
    // Jadwal (Pastel/Anime) / Catatan (Komik) dan muncul di atasnya; tabel developer lain tidak berubah. Geser /
    // ubah ukuran seperti widget lain (tersimpan per profil + tema).
    static let ideasDevClassic = WidgetSpec(id: "ideas", cardSize: NSSize(width: 300, height: 240), defaultTopLeft: NSPoint(x: 24, y: 614))
    static let ideasDevComic = WidgetSpec(id: "ideas", cardSize: NSSize(width: 290, height: 250), defaultTopLeft: NSPoint(x: 328, y: 646))

    static func table(_ kind: ThemeKind, _ profile: ProfileKind) -> [WidgetSpec] {
        switch profile {
        case .developer: return kind == .comic ? comic + [devToolsComic, ideasDevComic] : classic + [devToolsClassic, ideasDevClassic]
        case .marketing: return kind == .comic ? marketingComic : marketingClassic
        case .design: return kind == .comic ? designComic : designClassic
        }
    }
}

// MARK: - File data JSON (folder data, dibagi dengan deskctl)

enum DataFile {
    static func url(_ name: String) -> URL { AppPaths.support.appendingPathComponent(name) }

    static func modDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// nil = file tidak ada atau bukan objek JSON.
    static func read(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Baca → ubah → tulis atomik, di bawah kunci yang sama dengan deskctl (`.deskctl.lock`, flock) supaya app dan
    /// deskctl tidak saling menimpa. `change` mengembalikan false = batal. File yang ada tapi rusak tidak ditimpa.
    @discardableResult
    static func update(_ url: URL, empty: [String: Any] = [:], _ change: (inout [String: Any]) -> Bool) -> Bool {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.appendingPathComponent(".deskctl.lock").path, O_CREAT | O_RDWR, 0o644)
        var locked = false
        if fd >= 0 {
            // Tidak menunggu lama: deskctl bisa memegang kunci sambil menunggu app (perintah kalender).
            for _ in 0..<25 {
                if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
                usleep(20_000)
            }
        }
        defer {
            if fd >= 0 {
                if locked { flock(fd, LOCK_UN) }
                close(fd)
            }
        }
        var obj: [String: Any]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let o = read(url) else {
                DebugLog.write("\(url.lastPathComponent) tidak valid; tidak ditulis")
                return false
            }
            obj = o
        } else {
            obj = empty
        }
        guard change(&obj) else { return false }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            DebugLog.write("gagal menulis \(url.lastPathComponent): \(error)")
            return false
        }
    }

    static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// Id berikutnya: angka terbesar + 1 (sama dengan deskctl).
    static func nextID(_ items: [[String: Any]]) -> String {
        let nums = items.compactMap { str($0["id"]).flatMap { Int($0) } }
        return String((nums.max() ?? items.count) + 1)
    }
}

/// Store untuk satu file JSON di folder data: dimuat ulang saat file berubah dari luar (cek tanggal ubah tiap 2 dtk).
@MainActor
class JSONWatchStore: ObservableObject {
    let url: URL
    @Published var error: String?
    private var lastMod: Date?
    private var poller: Timer?

    /// `watch: false` = sekali baca (render uji).
    init(url: URL, watch: Bool = true) {
        self.url = url
        reload(force: true)
        guard watch else { return }
        poller = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func stop() { poller?.invalidate(); poller = nil }

    func reload(force: Bool = false) {
        let mod = DataFile.modDate(url)
        guard force || mod != lastMod else { return }
        lastMod = mod
        guard mod != nil else { error = nil; parse([:]); return }
        guard let obj = DataFile.read(url) else {
            error = "\(url.lastPathComponent) tidak valid"     // pertahankan data terakhir yang valid
            return
        }
        error = nil
        parse(obj)
    }

    /// Isi properti dari objek JSON (di-override).
    func parse(_ obj: [String: Any]) {}

    /// Ubah file lalu muat ulang.
    func mutate(_ change: (inout [String: Any]) -> Void) {
        DataFile.update(url) { change(&$0); return true }
        reload(force: true)
    }
}

// MARK: - Komponen kecil yang mengikuti tema (klasik / komik)

extension Palette {
    /// Teks isi widget.
    func body(_ size: CGFloat, bold: Bool = false) -> Font {
        isComic ? (bold ? Comic.handBold(size) : Comic.hand(size)) : Theme.font(size, bold ? .bold : .medium)
    }
    /// Label kecil / angka.
    func label(_ size: CGFloat) -> Font { isComic ? Comic.title(size + 1) : Theme.font(size, .bold) }
    var text: Color { isComic ? Comic.ink : ink }
    var textSoft: Color { isComic ? Comic.ink.opacity(0.65) : inkSoft }
}

/// Kartu widget: WidgetCard (Pastel/Anime) atau ComicPanel (Komik).
struct KitCard<Content: View>: View {
    @Environment(\.palette) private var p
    let emoji: String
    let title: String
    var captionColor: Color = Comic.yellow
    var tilt: Double = 0
    var trailing: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        if p.isComic {
            ComicPanel(caption: title, captionColor: captionColor, tilt: tilt, trailing: trailing, content: content)
        } else {
            WidgetCard(emoji: emoji, title: title, accent: p.accent, content: content)
        }
    }
}

/// Tombol ikon kecil (bulat di klasik, kotak ber-outline di komik).
struct KitIconButton: View {
    @Environment(\.palette) private var p
    let system: String
    var fill: Color? = nil
    var help: String = ""
    var size: CGFloat = 20
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(p.text)
                .frame(width: size, height: size)
                .background {
                    if p.isComic {
                        Rectangle().fill(fill ?? .white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                    } else {
                        Circle().fill(fill ?? p.soft)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help(help)
    }
}

/// Tombol teks kecil (kapsul di klasik, stiker di komik).
struct KitButton: View {
    @Environment(\.palette) private var p
    let title: String
    var primary = false
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Group {
            if p.isComic {
                Button(title.uppercased(), action: action)
                    .buttonStyle(StickerButtonStyle(fill: primary ? Comic.red : .white, text: primary ? .white : Comic.ink, size: 12, tilt: 0))
            } else {
                Button(title, action: action)
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: primary))
            }
        }
        .lineLimit(1)
        .fixedSize()        // label tombol tidak pernah dipecah per huruf di kartu sempit
        .pointingHand()
        .help(help)
    }
}

/// Kotak teks satu baris.
struct KitField: View {
    @Environment(\.palette) private var p
    let placeholder: String
    @Binding var text: String
    var mono = false
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? .system(size: 11.5, design: .monospaced) : p.body(12))
            .foregroundStyle(p.text)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background {
                if p.isComic {
                    Rectangle().fill(.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.isAnime ? p.soft : Color.white.opacity(0.75))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line.opacity(0.7), lineWidth: 1))
                }
            }
            .onSubmit(onSubmit)
    }
}

/// Latar baris daftar.
struct KitRow: ViewModifier {
    @Environment(\.palette) private var p
    var highlighted = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background {
                if p.isComic {
                    Rectangle().fill(highlighted ? Comic.yellow.opacity(0.6) : .white)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(highlighted ? p.accent.opacity(p.isAnime ? 0.3 : 0.18) : p.rowFill)
                }
            }
    }
}

extension View {
    func kitRow(highlighted: Bool = false) -> some View { modifier(KitRow(highlighted: highlighted)) }
}

/// Progress bar 0…1 (lebih dari 1 dipotong).
struct KitBar: View {
    @Environment(\.palette) private var p
    let fraction: Double
    var done = false
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            let w = g.size.width * min(max(fraction, 0), 1)
            if p.isComic {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white)
                    Rectangle().fill(done ? Comic.cyan : Comic.red).frame(width: w)
                }
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
            } else {
                ZStack(alignment: .leading) {
                    Capsule().fill(p.soft)
                    Capsule().fill(done ? AnyShapeStyle(Color(hex: 0x7BD389))
                                        : AnyShapeStyle(LinearGradient(colors: p.ringColors, startPoint: .leading, endPoint: .trailing)))
                        .frame(width: fraction > 0 ? max(height, w) : 0)
                }
            }
        }
        .frame(height: p.isComic ? height + 2 : height)
    }
}

/// Keadaan kosong di tengah kartu.
struct KitEmpty: View {
    @Environment(\.palette) private var p
    let title: String
    var hint: String? = nil

    var body: some View {
        VStack(spacing: 5) {
            if p.isComic {
                Text(title.uppercased()).font(Comic.title(18)).foregroundStyle(Comic.ink)
            } else {
                Text(p.emptyEmoji).font(.system(size: 28))
                Text(title).font(Theme.font(13, .semibold)).foregroundStyle(p.ink)
            }
            if let hint {
                Text(hint).font(p.isComic ? Comic.hand(11) : Theme.font(10.5)).foregroundStyle(p.textSoft)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
