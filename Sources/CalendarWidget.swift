import SwiftUI
import Combine

struct CalendarWidget: View {
    @Environment(\.palette) private var p
    @State var monthOffset = 0
    @State var today = Date()
    /// Tanggal yang punya aktivitas audit diberi titik; klik tanggal → Audit UI & Jadwal pindah ke tanggal itu.
    @ObservedObject var audit: AuditStore
    @ObservedObject var day = DaySelection.shared
    let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Theme.idLocale
        c.firstWeekday = 2 // Senin
        return c
    }

    var shownMonth: Date {
        let start = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        return cal.date(byAdding: .month, value: monthOffset, to: start)!
    }

    var monthTitle: String {
        let f = DateFormatter()
        f.locale = Theme.idLocale
        f.dateFormat = "LLLL yyyy"
        return f.string(from: shownMonth).capitalized(with: Theme.idLocale)
    }

    let weekdays = ["Sen", "Sel", "Rab", "Kam", "Jum", "Sab", "Min"]

    /// 42 sel (6 minggu); nil = sel kosong.
    var cells: [Int?] {
        let first = shownMonth
        let days = cal.range(of: .day, in: .month, for: first)!.count
        let wd = cal.component(.weekday, from: first) // 1 = Minggu
        let lead = (wd - cal.firstWeekday + 7) % 7
        var out: [Int?] = Array(repeating: nil, count: lead)
        out += (1...days).map { Optional($0) }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    func isToday(_ day: Int) -> Bool {
        cal.isDate(shownMonth, equalTo: today, toGranularity: .month)
            && cal.component(.day, from: today) == day
    }

    func date(_ dayNum: Int) -> Date {
        cal.date(byAdding: .day, value: dayNum - 1, to: shownMonth) ?? shownMonth
    }

    func isSelected(_ dayNum: Int) -> Bool {
        !day.isToday && cal.isDate(date(dayNum), inSameDayAs: day.day)
    }

    func select(_ dayNum: Int) {
        day.select(date(dayNum))
    }

    var activity: Set<Date> { audit.activityDays }
    func hasActivity(_ dayNum: Int, in set: Set<Date>) -> Bool {
        set.contains(Calendar.current.startOfDay(for: date(dayNum)))
    }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var classicBody: some View {
        WidgetCard(emoji: p.calendarEmoji, title: "Kalender", accent: p.accent) {
            VStack(spacing: 8) {
                HStack {
                    arrow("chevron.left") { monthOffset -= 1 }
                    Spacer()
                    Text(monthTitle)
                        .font(Theme.font(15, .bold))
                        .foregroundStyle(p.ink)
                        .onTapGesture(count: 2) { monthOffset = 0 }
                        .help("Klik dua kali untuk kembali ke bulan ini")
                    Spacer()
                    arrow("chevron.right") { monthOffset += 1 }
                }
                let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
                LazyVGrid(columns: cols, spacing: 4) {
                    ForEach(Array(weekdays.enumerated()), id: \.offset) { i, w in
                        Text(w)
                            .font(Theme.font(11, .semibold))
                            .foregroundStyle(i >= 5 ? p.accent : p.inkSoft)
                    }
                    let act = activity
                    ForEach(Array(cells.enumerated()), id: \.offset) { i, d in
                        dayCell(d, weekend: i % 7 >= 5, active: d.map { hasActivity($0, in: act) } ?? false)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .onReceive(tick) { _ in today = Date() }
    }

    @ViewBuilder
    func dayCell(_ day: Int?, weekend: Bool, active: Bool) -> some View {
        if let day {
            let on = isToday(day)
            let sel = isSelected(day)
            Text("\(day)")
                .font(Theme.font(13, on || sel ? .bold : .medium))
                .foregroundStyle(on ? Color.white : (weekend ? p.accent.opacity(0.9) : p.ink))
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? p.accent : (sel ? p.accent.opacity(0.18) : Color.clear)))
                .overlay(Circle().strokeBorder(p.accent, lineWidth: sel ? 2 : 0))
                .overlay(alignment: .bottom) {
                    if active {
                        Circle().fill(on ? Color.white : p.accent).frame(width: 4, height: 4).offset(y: -2)
                    }
                }
                .shadow(color: on ? p.accent.opacity(0.4) : .clear, radius: 4, y: 2)
                .contentShape(Circle())
                .onTapGesture { select(day) }
                .pointingHand()
                .help(active ? "Ada aktivitas audit · klik untuk melihat tanggal ini" : "Klik untuk melihat tanggal ini")
        } else {
            Color.clear.frame(width: 28, height: 28)
        }
    }

    func arrow(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(p.ink)
                .frame(width: 24, height: 24)
                .background(Circle().fill(p.soft))
        }
        .buttonStyle(.plain)
    }
}
