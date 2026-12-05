import SwiftUI
import Combine

// MARK: - Tanggal yang dipilih (dipakai bersama Audit UI, Jadwal, dan Kalender)

@MainActor
final class DaySelection: ObservableObject {
    static let shared = DaySelection()

    /// nil = ikut hari ini (berganti otomatis tengah malam).
    @Published private(set) var picked: Date?
    @Published private(set) var today = Calendar.current.startOfDay(for: Date())
    private var timer: Timer?

    /// Hanya untuk render uji: tanggal tetap, tanpa timer.
    init(fixed: Date) {
        let s = Calendar.current.startOfDay(for: fixed)
        picked = s == today ? nil : s
    }

    private init() {
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshToday() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshToday() }
        }
    }

    var day: Date { picked ?? today }
    var isToday: Bool { picked == nil }

    func select(_ d: Date) {
        let s = Calendar.current.startOfDay(for: d)
        picked = s == today ? nil : s
        DebugLog.write("day selected \(Self.isoDay.string(from: day))")
    }

    func shift(_ days: Int) {
        if let d = Calendar.current.date(byAdding: .day, value: days, to: day) { select(d) }
    }

    func goToday() { picked = nil }

    private func refreshToday() {
        let t = Calendar.current.startOfDay(for: Date())
        if t != today { today = t; if picked == t { picked = nil } }
    }

    static let isoDay: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let shortFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "d MMM"; return f
    }()
    static let longFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "EEE, d MMM"; return f
    }()

    /// "Hari ini", "Kemarin", "Besok", atau "Sen, 1 Des".
    func label(_ d: Date? = nil) -> String {
        let d = d ?? day
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: today) { return "Hari ini" }
        if let y = cal.date(byAdding: .day, value: -1, to: today), cal.isDate(d, inSameDayAs: y) { return "Kemarin" }
        if let t = cal.date(byAdding: .day, value: 1, to: today), cal.isDate(d, inSameDayAs: t) { return "Besok" }
        return Self.longFmt.string(from: d).replacingOccurrences(of: ".", with: "")
    }
}

// MARK: - Item audit per tanggal

extension AuditItem {
    /// Semua titik waktu yang tercatat (history + startedAt/finishedAt).
    var eventDates: [Date] {
        history.map(\.at) + [startedAt, finishedAt, revisionStartedAt, cancelledAtRaw].compactMap { $0 }
    }

    /// Hari tugas dibuat: createdAt → startedAt → titik waktu paling awal → pertama terlihat oleh app.
    var createdDay: Date? {
        (createdAt ?? startedAt ?? eventDates.min() ?? firstSeen).map { Calendar.current.startOfDay(for: $0) }
    }

    /// Waktu selesai: finishedAt → "selesai" terakhir di history → (selesai tanpa catatan waktu) hari dibuat.
    var effectiveFinish: Date? {
        if isCancelled { return cancelledAt ?? finishedAt ?? eventDates.max() ?? firstSeen }
        if let f = finishedAt { return f }
        if let h = history.last(where: { $0.kind == "selesai" }) { return h.at }
        return isDone ? (createdAt ?? startedAt ?? eventDates.max() ?? firstSeen) : nil
    }

    /// Status pada akhir hari `dayEnd` menurut history; nil = tidak bisa diturunkan.
    func status(before dayEnd: Date) -> String? {
        var ev = history.map { ($0.at, $0.kind, $0.to) }
        if let s = startedAt, !history.contains(where: { $0.kind == "mulai" }) { ev.append((s, "mulai", nil)) }
        if let f = finishedAt, !history.contains(where: { $0.kind == "selesai" }) { ev.append((f, "selesai", nil)) }
        if ev.isEmpty { return status == "belum" ? "belum" : nil }
        guard let last = ev.filter({ $0.0 < dayEnd }).max(by: { $0.0 < $1.0 }) else { return "belum" }
        switch last.1 {
        case "mulai": return "berjalan"
        case "menunggu-pr", "review", "revisi", "hold", "selesai", "belum": return last.1   // "belum": dibuka lagi (mode manual)
        case "lanjut": return last.2 ?? "berjalan"      // resume: kembali ke status sebelum hold
        case "batal": return "dibatalkan"
        default: return nil
        }
    }
}

extension AuditStore {
    /// Daftar untuk tanggal `day`:
    /// - hari ini: semua yang belum selesai (termasuk dari hari sebelumnya, diberi `carriedFrom`)
    ///   + yang selesai hari ini;
    /// - tanggal depan: hanya tugas yang dibuat/dimulai di tanggal itu (tugas lanjutan baru ikut
    ///   setelah harinya tiba);
    /// - tanggal lampau: tugas yang terbuka/dikerjakan di hari itu dengan status pada akhir hari itu
    ///   (dari history; kalau tidak bisa, status sekarang dengan `statusApprox`).
    func items(on day: Date) -> [AuditItem] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return items }
        let today = cal.startOfDay(for: now)
        var out: [AuditItem] = []
        for var it in items {
            let created = it.createdDay ?? today
            if start > today {
                let own = [it.createdAt, it.startedAt].compactMap { $0 }.contains { $0 >= start && $0 < end }
                guard own else { continue }
            } else if start == today {
                let fin = it.effectiveFinish
                let doneThatDay = it.isClosed && fin.map { $0 >= start && $0 < end } == true
                // Selesai/batal di hari lain → tidak tampil; selesai tanpa waktu → anggap selesai hari dibuat.
                guard !it.isClosed ? created < end : doneThatDay else { continue }
                if !it.isClosed && created < start { it.carriedFrom = created }
            } else {
                guard created < end else { continue }
                if let fin = it.effectiveFinish, fin < start { continue }       // sudah selesai sebelum hari itu
                if let st = it.status(before: end) {
                    it.status = st
                } else {
                    it.statusApprox = true
                }
                if !it.isClosed && created < start { it.carriedFrom = created }
            }
            out.append(it)
        }
        return out
    }

    /// Hari-hari yang punya aktivitas audit (dibuat, mulai, menunggu PR, review, revisi, hold, selesai) — untuk titik di Kalender.
    var activityDays: Set<Date> {
        let cal = Calendar.current
        var s = Set<Date>()
        for it in items {
            for d in it.eventDates { s.insert(cal.startOfDay(for: d)) }
            if let c = it.createdDay { s.insert(c) }
        }
        return s
    }
}

/// Catatan "pertama terlihat" untuk tugas tanpa createdAt/startedAt (AppPaths.support/audit-seen.json).
/// audit.json milik PM tidak ditulis oleh app.
@MainActor
enum AuditSeen {
    static let url = AppPaths.support.appendingPathComponent("audit-seen.json")
    private static var cache: [String: Date]?

    static func firstSeen(ids: [String], now: Date = Date()) -> [String: Date] {
        var m = cache ?? load()
        var changed = false
        for id in ids where m[id] == nil { m[id] = now; changed = true }
        cache = m
        if changed { save(m) }
        return m
    }

    private static func load() -> [String: Date] {
        guard let data = try? Data(contentsOf: url),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else { return [:] }
        return raw.compactMapValues { CalendarBridge.parseDate($0) }
    }

    private static func save(_ m: [String: Date]) {
        let f = ISO8601DateFormatter()
        let raw = m.mapValues { f.string(from: $0) }
        if let data = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - Navigasi tanggal (dipakai Audit UI dan Jadwal)

struct DayNavBar: View {
    @Environment(\.palette) private var p
    @ObservedObject var day: DaySelection = .shared
    var compact = false
    var showLabel = true

    var body: some View {
        if p.isComic { comic } else { classic }
    }

    private var classic: some View {
        HStack(spacing: 4) {
            arrow("chevron.left", help: "Hari sebelumnya") { day.shift(-1) }
            if showLabel {
            Text(day.label())
                .font(Theme.font(compact ? 11 : 12, .bold))
                .foregroundStyle(day.isToday ? p.ink : p.accent)
                .lineLimit(1).fixedSize()
                .frame(minWidth: compact ? 62 : 78)
            }
            arrow("chevron.right", help: "Hari berikutnya") { day.shift(1) }
            if !day.isToday {
                Button(action: { day.goToday() }) { Text("Hari ini") }
                    .buttonStyle(.plain)
                    .font(Theme.font(10, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Capsule().fill(p.accent))
                    .pointingHand()
                    .help("Kembali ke hari ini")
            }
        }
    }

    private func arrow(_ name: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.ink)
                .frame(width: 18, height: 18).background(Circle().fill(p.soft))
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help(help)
    }

    private var comic: some View {
        HStack(spacing: 5) {
            Button("‹") { day.shift(-1) }.buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 12, tilt: 0))
                .pointingHand().help("Hari sebelumnya")
            if showLabel {
                Text(day.label().uppercased())
                    .font(Comic.title(compact ? 12 : 14))
                    .foregroundStyle(day.isToday ? Comic.ink : Comic.red)
                    .lineLimit(1).fixedSize()
            }
            Button("›") { day.shift(1) }.buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 12, tilt: 0))
                .pointingHand().help("Hari berikutnya")
            if !day.isToday {
                Button("HARI INI!") { day.goToday() }
                    .buttonStyle(StickerButtonStyle(fill: Comic.red, text: .white, size: 11, tilt: -2))
                    .pointingHand().help("Kembali ke hari ini")
            }
        }
    }
}
