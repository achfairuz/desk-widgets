import SwiftUI
import AppKit

// MARK: - Tugas mode manual (profil Marketing / Desain)
//
// Tanpa PM/AI: pengguna menambah tugas, mengubah status (belum → berjalan → selesai) dan menghapus langsung dari
// widget. Data = file tugas profil itu (tasks-marketing.json / tasks-design.json, format sama dengan audit.json;
// lihat AuditStore.fileName), jadi `deskctl task …` tetap jalan. Berbeda dari `deskctl task start/done`: tidak
// menyetel timer dan tidak membuat acara kalender.

enum ManualTasks {
    static let statuses = ["belum", "berjalan", "selesai"]

    /// Klik chip status: belum → berjalan → selesai → belum. Status lain (dari deskctl) → berjalan.
    static func next(_ status: String) -> String {
        switch status {
        case "berjalan", "revisi": return "selesai"
        case "selesai": return "belum"
        default: return "berjalan"
        }
    }

    /// Waktu lokal ISO 8601 dengan offset, tanpa pecahan detik (sama dengan `now_iso()` di deskctl).
    static func iso(_ d: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: d)
    }

    private static func index(_ items: [[String: Any]], _ id: String) -> Int? {
        items.indices.first { (DataFile.str(items[$0]["id"]) ?? "\($0 + 1)") == id }
    }

    private static func history(_ it: inout [String: Any], _ kind: String, at: String) {
        var h = it["history"] as? [[String: Any]] ?? []
        h.append(["at": at, "kind": kind])
        it["history"] = h
    }

    /// Tambah tugas (file tugas dibuat kalau belum ada). Mengembalikan id baru. `extra`: field tambahan (mis.
    /// estimateMin / note dari Rencana Ide); teks kosong dilewati.
    @discardableResult
    /// `listTitle`: judul daftar kalau file belum ada ("Audit UI" untuk audit.json, sama dengan `deskctl audit add`).
    static func add(url: URL, task: String, priority: String = "Sedang", area: String = "", createdAt: Date = Date(),
                    extra: [String: Any] = [:], listTitle: String = "Tugas") -> String? {
        let t = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        var newID: String?
        let now = iso()
        DataFile.update(url, empty: ["title": listTitle, "items": [[String: Any]]()]) { obj in
            var items = obj["items"] as? [[String: Any]] ?? []
            let id = DataFile.nextID(items)
            var it: [String: Any] = ["id": id, "area": area.trimmingCharacters(in: .whitespacesAndNewlines), "task": t, "scale": "",
                                     "priority": AuditPrio.levels.contains(priority) ? priority : "Sedang", "status": "belum",
                                     "createdAt": iso(createdAt)]
            for (k, v) in extra where !((v as? String)?.isEmpty ?? false) && it[k] == nil { it[k] = v }
            items.append(it)
            obj["items"] = items
            obj["updatedAt"] = now
            newID = id
            return true
        }
        return newID
    }

    /// Ubah status ke belum | berjalan | selesai, dengan field waktu dan history seperti deskctl.
    @discardableResult
    static func setStatus(url: URL, id: String, status: String) -> Bool {
        guard statuses.contains(status) else { return false }
        let now = iso()
        return DataFile.update(url) { obj in
            var items = obj["items"] as? [[String: Any]] ?? []
            guard let i = index(items, id) else { return false }
            var it = items[i]
            guard (DataFile.str(it["status"]) ?? "belum").lowercased() != status else { return false }
            for k in ["holdFrom", "holdReason", "heldAt", "holdTimerSec", "calKey"] { it.removeValue(forKey: k) }
            it["status"] = status
            switch status {
            case "berjalan":
                it["startedAt"] = now
                it.removeValue(forKey: "finishedAt")
                if it["createdAt"] == nil { it["createdAt"] = now }
                history(&it, "mulai", at: now)
            case "selesai":
                it["finishedAt"] = now
                history(&it, "selesai", at: now)
            default:
                it.removeValue(forKey: "startedAt")
                it.removeValue(forKey: "finishedAt")
                history(&it, "belum", at: now)
            }
            items[i] = it
            obj["items"] = items
            obj["updatedAt"] = now
            return true
        }
    }

    @discardableResult
    static func remove(url: URL, id: String) -> Bool {
        let now = iso()
        return DataFile.update(url) { obj in
            var items = obj["items"] as? [[String: Any]] ?? []
            guard let i = index(items, id) else { return false }
            items.remove(at: i)
            obj["items"] = items
            obj["updatedAt"] = now
            return true
        }
    }
}

extension AuditStore {
    func manualAdd(task: String, priority: String, area: String = "", on day: Date? = nil) {
        // Tanggal depan yang sedang dipilih: tugas dibuat untuk hari itu (09.00) supaya tampil di sana.
        var created = Date()
        if let day, day > Calendar.current.startOfDay(for: created) {
            created = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        if ManualTasks.add(url: url, task: task, priority: priority, area: area, createdAt: created) != nil { reloadIfChanged(force: true) }
    }

    func manualSetStatus(_ id: String, _ status: String) {
        if ManualTasks.setStatus(url: url, id: id, status: status) { reloadIfChanged(force: true) }
    }

    func manualRemove(_ id: String) {
        if selectedId == id { AuditDetail.shared.close() }
        if ManualTasks.remove(url: url, id: id) { reloadIfChanged(force: true) }
    }
}

// MARK: - Tampilan

extension AuditWidget {
    /// Judul di luar profil developer: judul profil ("Tugas Desain", "Tugas Marketing") bila file tugas masih memakai
    /// judul bawaan / judul audit developer ("Audit UI …"); judul buatan pengguna lainnya dipakai apa adanya.
    var displayTitle: String {
        guard manual else { return store.title }
        return store.fileMissing || store.title.hasPrefix("Audit UI") || store.title == "Tugas" ? profile.taskTitle : store.title
    }

    /// Kategori tugas baru: pilihan terakhir, atau kategori pertama profil.
    var currentCategory: String {
        let cats = profile.taskCategories
        return cats.contains(newCategory) ? newCategory : (cats.first ?? "")
    }

    func cycleCategory() {
        let cats = profile.taskCategories
        guard !cats.isEmpty else { return }
        let i = cats.firstIndex(of: currentCategory) ?? 0
        newCategory = cats[(i + 1) % cats.count]
    }

    /// Tanggal lampau hanya dilihat (status di sana adalah status hari itu).
    var manualEditable: Bool { day.day >= day.today }

    private func submitNew() {
        let t = newTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        store.manualAdd(task: t, priority: newPrio, area: currentCategory, on: day.isToday ? nil : day.day)
        newTask = ""
    }

    private func cyclePrio() {
        let i = AuditPrio.levels.firstIndex(of: newPrio) ?? 1
        newPrio = AuditPrio.levels[(i + 1) % AuditPrio.levels.count]
    }

    private func delete(_ it: AuditItem) {
        if confirmDelete == it.id {
            confirmDelete = nil
            store.manualRemove(it.id)
        } else {
            confirmDelete = it.id
            let id = it.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if confirmDelete == id { confirmDelete = nil } }
        }
    }

    private var emptyText: String {
        if dayItems.isEmpty {
            return day.isToday ? "Belum ada tugas. Tulis di atas lalu tekan ↩" : "Tidak ada tugas di \(day.label().lowercased())"
        }
        return "Tidak ada tugas \(filter.label.lowercased())"
    }

    // MARK: Klasik (Pastel / Anime)

    var manualClassic: some View {
        VStack(alignment: .leading, spacing: 8) {
            progressClassic
            if manualEditable {
                // Lebar: satu baris; sempit: kotak teks penuh, pilihan + Tambah di baris kedua.
                let layout = narrowInput ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    KitField(placeholder: "Tugas baru…", text: $newTask, onSubmit: submitNew)
                    HStack(spacing: 6) {
                        if !currentCategory.isEmpty {
                            classicChoice(Text(currentCategory), help: "Kategori tugas baru (klik untuk ganti)", action: cycleCategory)
                        }
                        classicChoice(Text(Image(systemName: "circle.fill")).font(.system(size: 6)).foregroundColor(prioColor(newPrio))
                                      + Text(" " + newPrio), help: "Prioritas tugas baru (klik untuk ganti)", action: cyclePrio)
                        if narrowInput { Spacer(minLength: 0) }
                        KitButton(title: "Tambah", primary: true, help: "Tambah tugas (↩)", action: submitNew).fixedSize()
                    }
                    .fixedSize(horizontal: !narrowInput, vertical: false)
                }
            }
            filterClassic
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    ForEach(shownItems) { it in interactive(it, manualRowClassic(it)) }
                    if shownItems.isEmpty {
                        Text(emptyText).font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft).padding(.top, 12)
                    }
                }
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
        }
    }

    private func classicChoice(_ label: Text, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label.font(Theme.font(10.5, .semibold)).foregroundStyle(p.ink).lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Capsule().fill(p.soft))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointingHand().help(help)
    }

    private func manualRowClassic(_ it: AuditItem) -> some View {
        let selected = store.selectedId == it.id
        return HStack(alignment: .center, spacing: 7) {
            Button(action: { store.manualSetStatus(it.id, ManualTasks.next(it.status)) }) { AuditStatusChip(item: it) }
                .buttonStyle(.plain).pointingHand().disabled(!manualEditable)
                .help("Klik: ubah ke \(StatusColor.label(ManualTasks.next(it.status)).lowercased())")
                .frame(width: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(it.task).font(Theme.font(11.5, .medium)).foregroundStyle(p.ink).lineLimit(2)
                    .strikethrough(it.isClosed, color: p.inkSoft)
                let sub = [it.area.isEmpty ? nil : it.area, dayTag(it), it.note].compactMap { $0 }
                if !sub.isEmpty {
                    Text(sub.joined(separator: " · ")).font(Theme.font(9.5)).foregroundStyle(p.inkSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !it.priority.isEmpty {
                HStack(spacing: 3) {
                    Circle().fill(prioColor(it.priority)).frame(width: 7, height: 7)
                    Text(it.priority).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).lineLimit(1).fixedSize()
                }
            }
            if manualEditable {
                Button(action: { delete(it) }) {
                    if confirmDelete == it.id {
                        Text("Hapus?").font(Theme.font(10, .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color(hex: 0xE5484D)))
                    } else {
                        Image(systemName: "trash").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(p.inkSoft)
                            .frame(width: 20, height: 20).background(Circle().fill(p.soft))
                    }
                }
                .buttonStyle(.plain).pointingHand()
                .help(confirmDelete == it.id ? "Klik sekali lagi untuk menghapus" : "Hapus tugas ini")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(rowFill(it)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(p.accent.opacity(selected ? 0.85 : 0), lineWidth: 1.5))
        .opacity(it.isClosed && !selected && hovered != it.id ? 0.62 : 1)
    }

    // MARK: Komik

    var manualComic: some View {
        VStack(alignment: .leading, spacing: 8) {
            DayNavBar(day: day)
            comicProgress
            if manualEditable {
                let layout = narrowInput ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 7))
                layout {
                    KitField(placeholder: "Tugas baru…", text: $newTask, onSubmit: submitNew)
                    HStack(spacing: 7) {
                        if !currentCategory.isEmpty {
                            Button(currentCategory.uppercased(), action: cycleCategory)
                                .buttonStyle(StickerButtonStyle(fill: Comic.cyan.opacity(0.6), size: 12, tilt: 0))
                                .pointingHand().help("Kategori tugas baru (klik untuk ganti)")
                        }
                        Button(newPrio.uppercased(), action: cyclePrio)
                            .buttonStyle(StickerButtonStyle(fill: prioColor(newPrio), size: 12, tilt: 0))
                            .pointingHand().help("Prioritas tugas baru (klik untuk ganti)")
                        Button("TAMBAH!", action: submitNew)
                            .buttonStyle(StickerButtonStyle(fill: Comic.red, text: .white, size: 12, tilt: -1))
                            .pointingHand().help("Tambah tugas (↩)")
                    }
                    .fixedSize()
                }
                .padding(.trailing, 4)
            }
            comicFilter
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(shownItems) { it in interactive(it, manualRowComic(it)) }
                        if shownItems.isEmpty {
                            Text(emptyText.uppercased()).font(Comic.title(13)).foregroundStyle(Comic.ink.opacity(0.6))
                                .padding(.vertical, 12)
                        }
                    }
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.never)
            }
            .background(Color.white)
            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
        }
        .measureWidth($contentWidth)
    }

    private func manualRowComic(_ it: AuditItem) -> some View {
        let selected = store.selectedId == it.id
        return HStack(alignment: .center, spacing: 7) {
            Button(action: { store.manualSetStatus(it.id, ManualTasks.next(it.status)) }) { AuditStatusChip(item: it) }
                .buttonStyle(.plain).pointingHand().disabled(!manualEditable)
                .help("Klik: ubah ke \(StatusColor.label(ManualTasks.next(it.status)).lowercased())")
                .frame(width: 64)
            VStack(alignment: .leading, spacing: 0) {
                Text(it.task).font(Comic.hand(11.5)).foregroundStyle(Comic.ink).lineLimit(2)
                    .strikethrough(it.isClosed, color: Comic.ink)
                let sub = [it.area.isEmpty ? nil : it.area, dayTag(it), it.note].compactMap { $0 }
                if !sub.isEmpty {
                    Text(sub.joined(separator: " · ").uppercased()).font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.6)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !it.priority.isEmpty {
                Text(it.priority.uppercased()).font(Comic.title(10)).foregroundStyle(Comic.ink).lineLimit(1).fixedSize()
                    .padding(.horizontal, 3).background(prioColor(it.priority))
                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
            }
            if manualEditable {
                Button(confirmDelete == it.id ? "HAPUS?" : "✕") { delete(it) }
                    .buttonStyle(StickerButtonStyle(fill: confirmDelete == it.id ? Comic.red : .white,
                                                    text: confirmDelete == it.id ? .white : Comic.ink, size: 11, tilt: 0))
                    .pointingHand()
                    .help(confirmDelete == it.id ? "Klik sekali lagi untuk menghapus" : "Hapus tugas ini")
                    .padding(.trailing, 3)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(comicRowFill(it))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Comic.ink.opacity(0.35)), alignment: .bottom)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: selected ? 2 : 0))
        .opacity(it.isClosed && !selected && hovered != it.id ? 0.55 : 1)
    }
}
