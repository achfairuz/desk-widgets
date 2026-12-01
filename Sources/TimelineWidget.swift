import SwiftUI
import EventKit
import Combine

struct TimelineEvent: Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let color: Color
    let calendarName: String

    /// Jenis acara dari awalan judul yang ditulis deskctl: "[Audit] …", "[Review] …", "[Revisi] …".
    enum Kind: String { case audit = "Audit", review = "Review", revisi = "Revisi" }
    var kind: Kind? {
        guard title.hasPrefix("["), let close = title.firstIndex(of: "]") else { return nil }
        return Kind(rawValue: String(title[title.index(after: title.startIndex)..<close]))
    }
    /// Judul tanpa awalan jenis (awalannya ditampilkan sebagai label kecil).
    var displayTitle: String {
        guard kind != nil, let close = title.firstIndex(of: "]") else { return title }
        let rest = title[title.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? title : rest
    }
    /// Id tugas audit dari "#<id>" di judul acara audit (mis. "[Audit] #3 …" → "3").
    var auditId: String? {
        guard kind != nil, let hash = title.firstIndex(of: "#") else { return nil }
        let id = title[title.index(after: hash)...].prefix { !$0.isWhitespace }
        return id.isEmpty ? nil : String(id)
    }
    var kindIcon: String {
        switch kind {
        case .audit: return "hammer.fill"
        case .review: return "eye.fill"
        case .revisi: return "arrow.triangle.2.circlepath"
        case nil: return ""
        }
    }
}

@MainActor
final class TimelineStore: ObservableObject {
    enum Access { case unknown, granted, denied }

    @Published var events: [TimelineEvent] = []
    @Published var access: Access = .unknown
    @Published var now = Date()

    let store = EKEventStore()
    var timer: Timer?
    private var daySub: AnyCancellable?

    init() {
        // Ikut tanggal yang dipilih di Kalender / Audit UI.
        daySub = DaySelection.shared.$picked.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        requestAccessAndLoad()
    }

    func requestAccessAndLoad() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
            reload()
        case .notDetermined:
            store.requestFullAccessToEvents { [weak self] granted, _ in
                Task { @MainActor in
                    self?.access = granted ? .granted : .denied
                    self?.reload()
                }
            }
        default:
            access = .denied
        }
    }

    func reload() {
        now = Date()
        guard access == .granted else { events = []; return }
        let cal = Calendar.current
        let start = cal.startOfDay(for: DaySelection.shared.day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        events = store.events(matching: pred)
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map { e in
                TimelineEvent(
                    id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                    title: e.title?.isEmpty == false ? e.title! : "(Tanpa judul)",
                    start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                    color: Color(nsColor: e.calendar?.color ?? NSColor(red: 1, green: 0.56, blue: 0.72, alpha: 1)),
                    calendarName: e.calendar?.title ?? "")
            }
    }
}

struct TimelineWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: TimelineStore
    /// Status tugas di audit.json: acara audit/review/revisi milik tugas yang sudah selesai ditandai beres.
    @ObservedObject var audit: AuditStore
    @ObservedObject var day = DaySelection.shared

    static let doneGreen = Color(hex: 0x2FA866)
    static let cancelGrey = Color(hex: 0x9A8C90)

    /// Tugas audit (status selesai) pemilik acara ini, kalau ada.
    func doneItem(_ e: TimelineEvent) -> AuditItem? {
        guard let id = e.auditId, let it = audit.items.first(where: { $0.id == id }), it.isClosed else { return nil }
        return it
    }

    /// Tugas audit pemilik acara [Audit]/[Review]/[Revisi] ini (untuk membuka popup detail).
    func auditItem(_ e: TimelineEvent) -> AuditItem? {
        guard let id = e.auditId else { return nil }
        return audit.items.first { $0.id == id }
    }

    /// Acara audit bisa diklik untuk membuka popup detail tugasnya (kursor tangan saat hover).
    @ViewBuilder
    func auditTappable<V: View>(_ e: TimelineEvent, _ v: V) -> some View {
        if let it = auditItem(e) {
            v.contentShape(Rectangle())
                .onTapGesture { AuditDetail.shared.open(it.id) }
                .pointingHand()
                .help("Klik untuk detail #\(it.id)")
        } else {
            v
        }
    }

    /// Waktu akhir yang ditampilkan: untuk tugas selesai tidak lewat dari finishedAt (akhir nyata, bukan estimasi).
    func shownEnd(_ e: TimelineEvent, done: AuditItem?) -> Date {
        guard done != nil else { return e.end }
        return min(e.end, done?.finishedAt ?? e.end)
    }

    enum Row: Identifiable {
        case event(TimelineEvent)
        case now(Date)
        var id: String {
            switch self {
            case .event(let e): return e.id
            case .now: return "__now__"
            }
        }
    }

    static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Theme.idLocale
        f.dateFormat = "HH.mm"
        return f
    }()

    static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Theme.idLocale
        f.dateFormat = "EEEE, d MMMM"
        return f
    }()

    var rows: [Row] {
        let timed = store.events.filter { !$0.allDay }
        guard day.isToday else { return timed.map { .event($0) } }   // garis "sekarang" hanya hari ini
        var out: [Row] = []
        var placed = false
        for e in timed {
            if !placed && e.start > store.now { out.append(.now(store.now)); placed = true }
            out.append(.event(e))
        }
        if !placed { out.append(.now(store.now)) }
        return out
    }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var classicBody: some View {
        WidgetCard(emoji: p.timelineEmoji, title: day.isToday ? "Jadwal Hari Ini" : "Jadwal", accent: p.line) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    Text(Self.dayFmt.string(from: day.day).capitalized(with: Theme.idLocale))
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(day.isToday ? p.inkSoft : p.accent)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    DayNavBar(compact: true, showLabel: false)
                }

                if store.events.isEmpty {
                    emptyState
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            let allDay = store.events.filter { $0.allDay }
                            if !allDay.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(allDay) { e in allDayChip(e) }
                                }
                                .padding(.bottom, 10)
                            }
                            ForEach(rows) { row in
                                switch row {
                                case .event(let e): auditTappable(e, eventRow(e))
                                case .now(let d): nowRow(d)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
            }
        }
    }

    var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Text(p.emptyEmoji).font(.system(size: 40))
            Text(store.access == .denied ? "Belum ada akses Kalender"
                 : "Tidak ada jadwal \(day.isToday ? "hari ini" : day.label().lowercased()) \(p.emptyEmoji)")
                .font(Theme.font(14, .semibold))
                .foregroundStyle(p.ink)
                .multilineTextAlignment(.center)
            Text(store.access == .denied
                 ? "Izinkan Desk Widgets di Pengaturan Sistem › Privasi › Kalender"
                 : "Waktunya santai ✦")
                .font(Theme.font(12))
                .foregroundStyle(p.inkSoft)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    func allDayChip(_ e: TimelineEvent) -> some View {
        HStack(spacing: 6) {
            Circle().fill(e.color).frame(width: 7, height: 7)
            Text(e.title).font(Theme.font(12, .semibold)).foregroundStyle(p.ink).lineLimit(1)
            Spacer(minLength: 0)
            Text("Seharian").font(Theme.font(10, .medium)).foregroundStyle(p.inkSoft)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(e.color.opacity(0.18)))
    }

    func rail<Dot: View>(@ViewBuilder dot: () -> Dot) -> some View {
        ZStack(alignment: .top) {
            Rectangle().fill(p.line).frame(width: 2)
            dot().padding(.top, 4)
        }
        .frame(width: 16)
    }

    func eventRow(_ e: TimelineEvent) -> some View {
        let done = doneItem(e)
        let end = shownEnd(e, done: done)
        let ongoing = done == nil && e.start <= store.now && e.end > store.now
        let past = done != nil || e.end <= store.now
        return HStack(alignment: .top, spacing: 8) {
            Text(Self.timeFmt.string(from: e.start))
                .font(Theme.font(12, .semibold))
                .foregroundStyle(p.inkSoft)
                .frame(width: 40, alignment: .trailing)
                .padding(.top, 2)
            rail {
                if let d = done {
                    Image(systemName: d.isCancelled ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white, d.isCancelled ? Self.cancelGrey : Self.doneGreen)
                        .background(Circle().fill(p.dotRing).padding(-1))
                } else {
                    Circle().fill(e.color)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(p.dotRing, lineWidth: 2))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if e.kind != nil || done != nil {
                    HStack(spacing: 4) {
                        if let k = e.kind { kindTag(k, icon: e.kindIcon, color: e.color) }
                        if let d = done { doneTag(cancelled: d.isCancelled) }
                    }
                }
                Text(e.displayTitle)
                    .font(Theme.font(13, .bold))
                    .foregroundStyle(p.ink)
                    .strikethrough(done != nil, color: p.inkSoft)
                    .lineLimit(2)
                Text("\(Self.timeFmt.string(from: e.start)) – \(Self.timeFmt.string(from: end))"
                     + (done.map { $0.isCancelled ? " · batal" : " · selesai" } ?? "")
                     + (e.calendarName.isEmpty ? "" : " · \(e.calendarName)"))
                    .font(Theme.font(11))
                    .foregroundStyle(p.inkSoft)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ongoing ? e.color.opacity(0.22) : p.rowFill))
            .padding(.bottom, 8)
        }
        .opacity(done != nil ? 0.6 : past ? 0.55 : 1)
    }

    /// Label "✓ SELESAI" untuk acara milik tugas audit yang sudah selesai.
    func doneTag(cancelled: Bool) -> some View {
        Text(cancelled ? "✖ BATAL" : "✓ SELESAI")
            .font(Theme.font(9, .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(cancelled ? Self.cancelGrey : Self.doneGreen))
    }

    /// Label kecil jenis acara audit (Audit / Review / Revisi) dengan warna kalendernya.
    func kindTag(_ k: TimelineEvent.Kind, icon: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 8, weight: .bold))
            Text(k.rawValue.uppercased()).font(Theme.font(9, .bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(Capsule().fill(color.opacity(0.16)))
    }

    func nowRow(_ d: Date) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(Self.timeFmt.string(from: d))
                .font(Theme.font(12, .bold))
                .foregroundStyle(p.now)
                .frame(width: 40, alignment: .trailing)
            ZStack {
                Rectangle().fill(p.line).frame(width: 2)
                Circle().fill(p.now).frame(width: 10, height: 10)
                    .shadow(color: p.now.opacity(0.6), radius: 4)
            }
            .frame(width: 16, height: 22)
            Rectangle().fill(p.now.opacity(0.7)).frame(height: 2)
            Text("sekarang ♡")
                .font(Theme.font(11, .bold))
                .foregroundStyle(p.now)
        }
        .padding(.bottom, 8)
    }
}
