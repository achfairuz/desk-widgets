import SwiftUI
import Combine

/// Catatan per tanggal: AppPaths.support/notes/<yyyy-MM-dd>.txt, mengikuti DaySelection (Kalender/Audit/Jadwal).
/// Tanggal lampau hanya dibaca; hari ini dan tanggal depan bisa diketik. `deskctl note` menambah ke file hari ini.
/// notes.txt lama dipindah sekali ke file hari ini (penanda notes/.migrated, dipakai juga oleh deskctl).
@MainActor
final class NotesStore: ObservableObject {
    @Published var text: String {
        didSet {
            guard !applyingExternal else { return }
            editedSinceSync = true
            scheduleSave()
        }
    }
    @Published private(set) var day: Date
    var saveWork: DispatchWorkItem?
    static let dir: URL = {
        let d = AppPaths.support.appendingPathComponent("notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let legacyURL: URL = AppPaths.support.appendingPathComponent("notes.txt")

    static func url(for day: Date) -> URL {
        dir.appendingPathComponent(DaySelection.isoDay.string(from: day) + ".txt")
    }

    /// File yang sedang ditampilkan (berganti hanya lewat setDay, setelah simpanan tertunda ditulis).
    private(set) var fileURL: URL
    /// Isi file terakhir yang kita baca/tulis ("" kalau file belum ada).
    private var diskBaseline: String
    /// Ada ketikan pengguna yang belum tersimpan.
    private var editedSinceSync = false
    private var applyingExternal = false
    private var lastMod: Date?
    private var poller: Timer?
    private var daySub: AnyCancellable?

    /// Tanggal lampau: hanya baca (aman dari salah ketik di catatan lama).
    var readOnly: Bool { day < Calendar.current.startOfDay(for: Date()) }

    init(selection sel: DaySelection? = nil) {
        let selection = sel ?? DaySelection.shared
        Self.migrateLegacy()
        let d = selection.day
        day = d
        fileURL = Self.url(for: d)
        let disk = try? String(contentsOf: Self.url(for: d), encoding: .utf8)
        diskBaseline = disk ?? ""
        text = disk ?? ""
        lastMod = Self.modDate(fileURL)
        // Muat ulang kalau file diubah dari luar (mis. `deskctl note`).
        poller = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkExternalChange() }
        }
        daySub = selection.$picked.combineLatest(selection.$today).dropFirst().receive(on: RunLoop.main).sink { [weak self] _, _ in
            MainActor.assumeIsolated { self?.setDay(selection.day) }
        }
    }

    /// Pindah tanggal: tulis dulu ketikan yang tertunda ke file tanggal lama, lalu muat file tanggal baru.
    func setDay(_ d: Date) {
        guard d != day else { return }
        flush()
        day = d
        fileURL = Self.url(for: d)
        let disk = try? String(contentsOf: fileURL, encoding: .utf8)
        diskBaseline = disk ?? ""
        editedSinceSync = false
        lastMod = Self.modDate(fileURL)
        setTextSilently(disk ?? "")
        DebugLog.write("notes day=\(DaySelection.isoDay.string(from: d))")
    }

    /// notes.txt lama → notes/<hari ini>.txt (digabung di depan isi yang sudah ada), sekali saja.
    static func migrateLegacy() {
        let marker = dir.appendingPathComponent(".migrated")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: marker.path) else { return }
        if let old = try? String(contentsOf: legacyURL, encoding: .utf8), !old.isEmpty {
            let today = url(for: Date())
            let cur = (try? String(contentsOf: today, encoding: .utf8)) ?? ""
            var merged = old
            if !cur.isEmpty { merged += (merged.hasSuffix("\n") ? "" : "\n") + cur }
            try? merged.write(to: today, atomically: true, encoding: .utf8)
            try? fm.moveItem(at: legacyURL, to: AppPaths.support.appendingPathComponent("notes.txt.migrated"))
            DebugLog.write("notes.txt migrated to \(today.lastPathComponent)")
        }
        try? Data().write(to: marker)
    }

    private static func modDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func setTextSilently(_ t: String) {
        applyingExternal = true
        text = t
        applyingExternal = false
    }

    func checkExternalChange() {
        let mod = Self.modDate(fileURL)
        guard mod != lastMod else { return }
        // Pengguna sedang mengetik / ada simpanan tertunda: biarkan save() yang menggabungkan.
        guard saveWork == nil, !editedSinceSync else { return }
        lastMod = mod
        let disk = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        guard disk != diskBaseline else { return }
        diskBaseline = disk
        if text != disk { setTextSilently(disk) }
        DebugLog.write("notes reloaded from disk")
    }

    func scheduleSave() {
        guard !readOnly else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Simpan teks pengguna. Kalau file berubah dari luar sejak terakhir dibaca, gabungkan:
    /// baris tambahan dari luar ditempel di akhir; perubahan lain dicadangkan ke notes.conflict-*.txt.
    private func save() {
        saveWork = nil
        var merged = text
        let disk = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        if disk != diskBaseline {
            if disk.hasPrefix(diskBaseline) {
                let suffix = String(disk.dropFirst(diskBaseline.count))
                if !merged.isEmpty && !merged.hasSuffix("\n") && !suffix.hasPrefix("\n") { merged += "\n" }
                merged += suffix
            } else {
                let stamp = Int(Date().timeIntervalSince1970)
                let backup = AppPaths.support.appendingPathComponent("notes.conflict-\(stamp).txt")
                try? disk.write(to: backup, atomically: true, encoding: .utf8)
                DebugLog.write("notes conflict, disk version saved to \(backup.lastPathComponent)")
            }
        }
        // Jangan membuat file kosong hanya karena tanggal dibuka.
        if merged.isEmpty && !FileManager.default.fileExists(atPath: fileURL.path) {
            editedSinceSync = false; return
        }
        try? merged.write(to: fileURL, atomically: true, encoding: .utf8)
        diskBaseline = merged
        editedSinceSync = false
        lastMod = Self.modDate(fileURL)
        if merged != text { setTextSilently(merged) }
    }

    func flush() {
        if let w = saveWork { w.cancel(); save() }
    }
}

struct NotesWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: NotesStore
    @ObservedObject var sel = DaySelection.shared
    @Environment(\.profile) var profile

    /// Judul: "Catatan" (per profil, ProfileKind.notesTitle) untuk hari ini, "Catatan · 30 Nov" untuk tanggal lain.
    var title: String {
        sel.isToday ? profile.notesTitle : "\(profile.notesTitle) · \(DaySelection.shortFmt.string(from: store.day))"
    }
    var hint: String {
        store.readOnly ? "Catatan tanggal lampau (hanya baca)" : (store.day > sel.today ? "Rencana untuk tanggal ini…" : "Ketik catatan di sini, tersimpan otomatis")
    }

    /// Editor untuk hari ini/tanggal depan; teks hanya-baca (bisa dipilih) untuk tanggal lampau.
    @ViewBuilder
    func editor(font: Font, color: Color) -> some View {
        ZStack(alignment: .topLeading) {
            if store.readOnly {
                ScrollView(.vertical) {
                    Text(store.text.isEmpty ? "Tidak ada catatan di tanggal ini" : store.text)
                        .font(font).foregroundStyle(color.opacity(store.text.isEmpty ? 0.5 : 1))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                }
                .scrollIndicators(.never)
            } else {
                TextEditor(text: $store.text)
                    .font(font)
                    .foregroundStyle(color)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                if store.text.isEmpty {
                    Text(hint).font(font).foregroundStyle(color.opacity(0.4))
                        .padding(.horizontal, 5).allowsHitTesting(false)
                }
            }
        }
    }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var classicBody: some View {
        WidgetCard(emoji: p.notesEmoji, title: title, accent: p.yellow) {
            ZStack(alignment: .bottomTrailing) {
                editor(font: Theme.font(14), color: p.ink)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(p.notesFill)
                    )
                Text(store.readOnly ? "🔒" : p.decoEmoji)
                    .font(.system(size: 18))
                    .opacity(0.7)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }
}
