import AppKit
import SwiftUI

// MARK: - Widget "Kanal Marketing" (profil Marketing)
//
// Pintasan Meta Ads, Google Analytics, Instagram, TikTok, Canva (app Canva bila terpasang, selain itu web) + kalender
// konten 7 hari (content-plan.json, juga `deskctl content …`): tambah dari widget (judul, kanal, tanggal), klik status
// untuk maju ide → draft → terjadwal → tayang, hapus. Konten lewat tanggal yang belum tayang tetap tampil (terlambat).

struct ContentPlanItem: Identifiable, Equatable {
    let id: String
    var date: String        // YYYY-MM-DD
    var title: String
    var channel: String
    var status: String      // ide | draft | terjadwal | tayang

    static let statuses = ["ide", "draft", "terjadwal", "tayang"]

    static func normStatus(_ s: String?) -> String {
        switch (s ?? "").lowercased().trimmingCharacters(in: .whitespaces) {
        case "draft": return "draft"
        case "terjadwal", "jadwal", "scheduled": return "terjadwal"
        case "tayang", "published", "live", "posted": return "tayang"
        default: return "ide"
        }
    }

    static func next(_ s: String) -> String {
        let i = statuses.firstIndex(of: s) ?? 0
        return statuses[(i + 1) % statuses.count]
    }

    static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let labelFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "EEE d"; return f
    }()

    var day: Date? { Self.dayFmt.date(from: date) }

    static func parse(_ obj: [String: Any]) -> [ContentPlanItem] {
        ((obj["items"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, d in
            guard let date = DataFile.str(d["date"]), dayFmt.date(from: date) != nil,
                  let title = DataFile.str(d["title"]), !title.isEmpty else { return nil }
            return ContentPlanItem(id: DataFile.str(d["id"]) ?? "\(i + 1)", date: date, title: title,
                                   channel: DataFile.str(d["channel"]) ?? "", status: normStatus(DataFile.str(d["status"])))
        }
    }

    /// Yang tampil di widget: hari ini s.d. 6 hari ke depan, plus yang lewat tapi belum tayang; urut tanggal.
    static func upcoming(_ items: [ContentPlanItem], today: Date = Date(), days: Int = 7) -> [ContentPlanItem] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: today)
        guard let end = cal.date(byAdding: .day, value: days, to: start) else { return items }
        return items.filter { it in
            guard let d = it.day else { return false }
            return (d >= start && d < end) || (d < start && it.status != "tayang")
        }
        .sorted { ($0.date, Int($0.id) ?? 0) < ($1.date, Int($1.id) ?? 0) }
    }
}

@MainActor
final class ChannelsStore: JSONWatchStore {
    static let fileURL = DataFile.url("content-plan.json")
    /// Kanal untuk konten baru (chip yang diputar).
    static let channels = ["Instagram", "TikTok", "Meta Ads", "Web"]

    @Published var items: [ContentPlanItem] = []
    @Published var tools: [ToolEntry] = []

    init(watch: Bool = true) {
        super.init(url: Self.fileURL, watch: watch)
        tools = ToolEntry.resolve(ToolCatalog.marketing)
    }

    override func parse(_ obj: [String: Any]) {
        let l = ContentPlanItem.parse(obj)
        if l != items { items = l }
    }

    func add(title: String, channel: String, date: Date) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        mutate { obj in
            var list = obj["items"] as? [[String: Any]] ?? []
            list.append(["id": DataFile.nextID(list), "date": ContentPlanItem.dayFmt.string(from: date), "title": t,
                         "channel": channel, "status": "ide"])
            obj["items"] = list
        }
    }

    private func edit(_ id: String, _ change: @escaping (inout [String: Any]) -> Void) {
        mutate { obj in
            var list = obj["items"] as? [[String: Any]] ?? []
            guard let i = list.indices.first(where: { (DataFile.str(list[$0]["id"]) ?? "\($0 + 1)") == id }) else { return }
            if list[i]["id"] == nil { list[i]["id"] = id }
            change(&list[i])
            obj["items"] = list
        }
    }

    func cycleStatus(_ it: ContentPlanItem) { edit(it.id) { $0["status"] = ContentPlanItem.next(it.status) } }

    func remove(_ id: String) {
        mutate { obj in
            let list = obj["items"] as? [[String: Any]] ?? []
            obj["items"] = list.enumerated().filter { (DataFile.str($0.element["id"]) ?? "\($0.offset + 1)") != id }.map(\.element)
        }
    }
}

struct ChannelsWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: ChannelsStore
    @State private var newTitle = ""
    @State private var channelIdx = 0
    @State private var dayOffset = 0
    @State private var confirmDelete: String?
    @State private var width: CGFloat = 0

    private var today: Date { Calendar.current.startOfDay(for: Date()) }
    private var newDate: Date { Calendar.current.date(byAdding: .day, value: dayOffset, to: today) ?? today }
    private var dayLabel: String {
        switch dayOffset {
        case 0: return "Hari ini"
        case 1: return "Besok"
        default: return ContentPlanItem.labelFmt.string(from: newDate)
        }
    }

    var body: some View {
        KitCard(emoji: "📣", title: "Kanal Marketing", captionColor: Comic.yellow, tilt: 0.5) {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(store.tools) { t in ToolTile(entry: t, compact: true) { t.open() } }
                }
                ToolSection(title: "Kalender konten · 7 hari")
                addRow
                ScrollView(.vertical) {
                    VStack(spacing: p.isComic ? 4 : 3) {
                        let list = ContentPlanItem.upcoming(store.items)
                        ForEach(list) { it in row(it) }
                        if list.isEmpty {
                            Text("Belum ada rencana konten minggu ini").font(p.body(10.5)).foregroundStyle(p.textSoft).padding(.top, 6)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .measureWidth($width)
        }
    }

    private func chip(_ text: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(p.isComic ? text.uppercased() : text)
                .font(p.isComic ? Comic.title(11) : Theme.font(10.5, .semibold))
                .foregroundStyle(p.text).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background {
                    if p.isComic {
                        Rectangle().fill(Comic.cyan.opacity(0.5)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                    } else {
                        Capsule().fill(p.soft)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointingHand().help(help)
    }

    /// Lebar: satu baris; sempit (< 380 pt): kotak teks penuh, pilihan + Tambah di baris kedua.
    private var addRow: some View {
        let narrow = width > 0 && width < 380
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            KitField(placeholder: "Konten baru…", text: $newTitle, onSubmit: save)
            HStack(spacing: 5) {
                chip(ChannelsStore.channels[channelIdx % ChannelsStore.channels.count], help: "Kanal (klik untuk ganti)") {
                    channelIdx = (channelIdx + 1) % ChannelsStore.channels.count
                }
                chip(dayLabel, help: "Tanggal tayang (klik untuk maju sehari)") { dayOffset = (dayOffset + 1) % 7 }
                if narrow { Spacer(minLength: 0) }
                KitButton(title: "Tambah", primary: true, help: "Tambah ke kalender konten (↩)", action: save)
            }
            .fixedSize(horizontal: !narrow, vertical: false)
        }
    }

    private func save() {
        store.add(title: newTitle, channel: ChannelsStore.channels[channelIdx % ChannelsStore.channels.count], date: newDate)
        newTitle = ""
    }

    private func statusFill(_ s: String) -> Color {
        switch s {
        case "draft": return p.isComic ? Comic.yellow : Color(hex: 0xFFC65C, alpha: p.isAnime ? 0.55 : 0.6)
        case "terjadwal": return p.isComic ? Comic.cyan : Color(hex: 0x8AB4FF, alpha: p.isAnime ? 0.55 : 0.6)
        case "tayang": return p.isComic ? Color(hex: 0x7BD389) : Color(hex: 0x7BD389, alpha: p.isAnime ? 0.5 : 0.55)
        default: return p.isComic ? .white : p.soft
        }
    }

    private func row(_ it: ContentPlanItem) -> some View {
        let late = (it.day ?? today) < today
        return HStack(spacing: 6) {
            Text(it.day.map { ContentPlanItem.labelFmt.string(from: $0) } ?? it.date)
                .font(p.isComic ? Comic.title(11) : Theme.font(10, .bold))
                .foregroundStyle(late ? (p.isComic ? Comic.red : Color(hex: 0xE5484D)) : p.text)
                .lineLimit(1).fixedSize()
                .frame(minWidth: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(it.title).font(p.body(11.5, bold: true)).foregroundStyle(p.text).lineLimit(1)
                    .strikethrough(it.status == "tayang", color: p.textSoft)
                if !it.channel.isEmpty {
                    Text(it.channel + (late ? " · terlambat" : "")).font(p.body(9.5)).foregroundStyle(p.textSoft).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: { store.cycleStatus(it) }) {
                Text(p.isComic ? it.status.uppercased() : it.status)
                    .font(p.isComic ? Comic.title(10.5) : Theme.font(10, .bold)).foregroundStyle(p.text)
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background {
                        if p.isComic {
                            Rectangle().fill(statusFill(it.status)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.3))
                        } else {
                            Capsule().fill(statusFill(it.status))
                        }
                    }
            }
            .buttonStyle(.plain).pointingHand().help("Klik: ubah ke \(ContentPlanItem.next(it.status))")
            Button(action: { delete(it) }) {
                if confirmDelete == it.id {
                    Text("Hapus?").font(p.body(10, bold: true)).foregroundStyle(.white).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color(hex: 0xE5484D)))
                } else {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.textSoft)
                        .frame(width: 16, height: 16)
                }
            }
            .buttonStyle(.plain).pointingHand()
            .help(confirmDelete == it.id ? "Klik sekali lagi untuk menghapus" : "Hapus dari kalender konten")
        }
        .kitRow()
        .opacity(it.status == "tayang" ? 0.65 : 1)
    }

    private func delete(_ it: ContentPlanItem) {
        if confirmDelete == it.id {
            confirmDelete = nil
            store.remove(it.id)
        } else {
            confirmDelete = it.id
            let id = it.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if confirmDelete == id { confirmDelete = nil } }
        }
    }
}
