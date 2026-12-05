import SwiftUI
import AppKit

// MARK: - Dynamic Island: tampilan
//
// Dasar pil selalu hitam (menyatu dengan notch); tema hanya mengganti aksen, huruf, dan (Komik) garis tepi tebal.
// Ukuran/radius berubah dengan animasi pegas, isi antar keadaan crossfade. "Reduce motion" mematikan keduanya.
// Tidak ada animasi berulang: detik timer hanya berubah saat timer jalan, jam hanya diperbarui tiap menit.

struct IslandStyle {
    let kind: ThemeKind
    var comic: Bool { kind == .comic }

    var accent: Color {
        switch kind {
        case .pastel: return Color(hex: 0xFF8FB8)
        case .anime: return Color(hex: 0xFFB7D0)
        case .comic: return Comic.yellow
        }
    }
    var accent2: Color {
        switch kind {
        case .pastel: return Color(hex: 0xD4C4FF)
        case .anime: return Color(hex: 0xFFD27A)
        case .comic: return Comic.cyan
        }
    }
    let text = Color.white
    let soft = Color.white.opacity(0.62)
    let row = Color.white.opacity(0.08)

    func font(_ size: CGFloat, bold: Bool = false) -> Font {
        if comic { return bold ? Comic.title(size + 1.5) : Comic.bold(size + 1) }
        return .system(size: size, weight: bold ? .bold : .medium, design: .rounded)
    }
    func digits(_ size: CGFloat) -> Font {
        comic ? Comic.title(size + 2) : .system(size: size, weight: .bold, design: .rounded)
    }

    func color(_ k: IslandKind) -> Color {
        switch k {
        case .timerDone: return accent
        case .taskStatus: return comic ? Comic.cyan : Color(hex: 0x7BD389)
        case .pmMessage: return comic ? Comic.cyan : Color(hex: 0x8AB4FF)
        case .pmDialog: return comic ? Comic.yellow : Color(hex: 0xFFD27A)
        case .agent: return comic ? Comic.red : Color(hex: 0xFF9C5C)
        case .conflict: return comic ? Color(hex: 0xFF7A3D) : ConflictChip.fill
        case .schedule: return accent2
        }
    }
}

struct IslandView: View {
    @ObservedObject var center: IslandCenter
    @ObservedObject var timer: TimerStore
    @ObservedObject var audit: AuditStore
    @ObservedObject var tm = ThemeManager.shared
    @ObservedObject var msgs = PMMessageStore.shared
    /// Render offscreen: tema tertentu, bukan tema aktif.
    var kindOverride: ThemeKind? = nil

    private var st: IslandStyle { IslandStyle(kind: kindOverride ?? tm.kind) }
    private var notch: NSSize? { center.screen.notch }

    var body: some View {
        let s = center.size
        let shape = UnevenRoundedRectangle(topLeadingRadius: s.topRadius, bottomLeadingRadius: s.bottomRadius,
                                           bottomTrailingRadius: s.bottomRadius, topTrailingRadius: s.topRadius, style: .continuous)
        ZStack(alignment: .top) {
            content
                .frame(width: s.width, height: s.height, alignment: .top)
                .background(shape.fill(Color.black))
                .clipShape(shape)
                .overlay {
                    if st.comic {
                        shape.strokeBorder(Comic.yellow, lineWidth: 2.5)
                    } else if kindOverride ?? tm.kind == .anime, center.mode != .compact {
                        shape.strokeBorder(st.accent.opacity(0.35), lineWidth: 1)
                    }
                }
                .shadow(color: .black.opacity(center.mode == .compact ? 0 : 0.35), radius: 10, x: 0, y: 4)
                .background(HoverSense { on in center.setHover(on) })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(Motion.anim(.spring(response: 0.42, dampingFraction: 0.8)), value: s)
        .animation(Motion.anim(.easeInOut(duration: 0.2)), value: center.mode)
    }

    @ViewBuilder private var content: some View {
        ZStack(alignment: .top) {
            switch center.mode {
            case .compact:
                compactRow(height: center.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { center.pin() }
                    .transition(.opacity)
            case .expanded:
                VStack(spacing: 0) {
                    if let n = notch {
                        compactRow(height: n.height).contentShape(Rectangle()).onTapGesture { center.pin() }
                    }
                    if let e = center.banner { banner(e) }
                }
                .padding(.vertical, notch == nil ? 4 : 0)
                .transition(.opacity)
            case .large:
                VStack(spacing: 0) {
                    if let n = notch { compactRow(height: n.height) }
                    IslandLargeView(center: center, timer: timer, audit: audit, msgs: msgs, st: st)
                }
                .padding(.vertical, notch == nil ? 5 : 0)
                .transition(.opacity)
            }
        }
    }

    // MARK: Kompak (juga baris atas di sekitar notch)

    private func compactRow(height: CGFloat) -> some View {
        let c = center.compact
        return HStack(spacing: 0) {
            left(c.left).frame(maxWidth: .infinity, alignment: .leading)
            if let n = notch { Color.clear.frame(width: n.width) } else { Spacer(minLength: 8) }
            right(c.right).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, notch == nil ? 12 : 14)
        .frame(height: height)
    }

    @ViewBuilder private func left(_ l: IslandLeft) -> some View {
        switch l {
        case .none: EmptyView()
        case let .task(id, title, count, revision):
            HStack(spacing: 5) {
                Image(systemName: revision ? "arrow.triangle.2.circlepath" : "play.fill")
                    .font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.black)
                    .frame(width: 15, height: 15)
                    .background(Circle().fill(revision ? RevisiColor.classic : st.accent))
                Text(notch == nil ? title : "#\(id)").font(st.font(11.5, bold: true)).foregroundStyle(st.text).lineLimit(1)
                if count > 1 { Text("+\(count - 1)").font(st.font(10, bold: true)).foregroundStyle(st.soft).fixedSize() }
            }
            .help("#\(id) \(title)")
        case .timer:
            Image(systemName: "timer").font(.system(size: 12, weight: .bold)).foregroundStyle(st.accent)
        case let .schedule(title, start):
            HStack(spacing: 5) {
                Image(systemName: "calendar").font(.system(size: 11, weight: .bold)).foregroundStyle(st.accent2)
                Text(notch == nil ? "\(AuditStore.timeFmt.string(from: start)) \(title)" : AuditStore.timeFmt.string(from: start))
                    .font(st.font(11.5, bold: true)).foregroundStyle(st.text).lineLimit(1)
            }
        }
    }

    @ViewBuilder private func right(_ r: IslandRight) -> some View {
        switch r {
        case .none: EmptyView()
        case let .timer(seconds, running):
            HStack(spacing: 4) {
                if !running { Image(systemName: "pause.fill").font(.system(size: 8, weight: .heavy)).foregroundStyle(st.soft) }
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                    .font(st.digits(13)).monospacedDigit().foregroundStyle(running ? st.accent : st.soft)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.anim(Motion.value), value: seconds)
            }
        case .clock:
            TimelineView(.everyMinute) { ctx in
                Text(AuditStore.timeFmt.string(from: ctx.date)).font(st.digits(12.5)).monospacedDigit().foregroundStyle(st.soft)
            }
        }
    }

    // MARK: Melebar

    private func banner(_ e: IslandEvent) -> some View {
        let col = st.color(e.kind)
        return HStack(spacing: 10) {
            Image(systemName: e.kind.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(col)
                .frame(width: 30, height: 30).background(Circle().fill(col.opacity(0.2)))
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(st.font(13, bold: true)).foregroundStyle(st.text).lineLimit(1)
                Text(e.detail).font(st.font(11)).foregroundStyle(st.soft).lineLimit(1)
            }
            Spacer(minLength: 4)
            if center.bannerExtra > 0 {
                Text("+\(center.bannerExtra)").font(st.font(10.5, bold: true)).foregroundStyle(st.text)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(st.row))
            }
            if e.kind.sticky {
                Text("Buka").font(st.font(11, bold: true)).foregroundStyle(.black)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(Capsule().fill(col))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: IslandGeometry.bannerHeight)
        .contentShape(Rectangle())
        .onTapGesture { center.perform(e) }
        .pointingHand()
        .help(e.kind.sticky ? "Klik untuk membuka" : "Klik untuk detail")
    }
}

// MARK: - Kartu besar

struct IslandLargeView: View {
    @ObservedObject var center: IslandCenter
    @ObservedObject var timer: TimerStore
    @ObservedObject var audit: AuditStore
    @ObservedObject var msgs: PMMessageStore
    let st: IslandStyle

    private typealias G = IslandGeometry

    var body: some View {
        VStack(spacing: G.largeSpacing) {
            task.frame(height: G.taskHeight)
            timerRow.frame(height: G.timerHeight)
            if center.hasInfo { info.frame(height: G.infoHeight) }
            if !center.alerts.isEmpty { alerts }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, G.largePad)
    }

    // Tugas berjalan + progres hari ini
    private var task: some View {
        let today = audit.items(on: DaySelection.shared.today).filter { !$0.isCancelled }
        let done = today.filter(\.isDone).count
        let running = audit.running
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let t = running.first {
                    Image(systemName: t.isRevision ? "arrow.triangle.2.circlepath" : "play.fill")
                        .font(.system(size: 9, weight: .heavy)).foregroundStyle(.black)
                        .frame(width: 20, height: 20).background(Circle().fill(t.isRevision ? RevisiColor.classic : st.accent))
                    Text("#\(t.id) \(t.task)").font(st.font(13, bold: true)).foregroundStyle(st.text).lineLimit(1)
                    Spacer(minLength: 4)
                    if running.count > 1 { chip("+\(running.count - 1) lagi") }
                    if let m = audit.elapsedMin(t) { Text(m == 0 ? "<1m" : AuditStore.duration(m)).font(st.font(11, bold: true)).foregroundStyle(st.soft).fixedSize() }
                } else {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(st.soft)
                        .frame(width: 20, height: 20)
                    Text("Tidak ada tugas berjalan").font(st.font(13, bold: true)).foregroundStyle(st.soft)
                    Spacer(minLength: 0)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if let t = running.first { center.openTask(t.id) } }
            .help(running.first.map { "Buka detail #\($0.id)" } ?? "")
            HStack(spacing: 8) {
                IslandBar(fraction: today.isEmpty ? 0 : Double(done) / Double(today.count), st: st)
                Text("\(done)/\(today.count) selesai hari ini").font(st.font(10.5, bold: true)).foregroundStyle(st.soft).fixedSize()
            }
        }
    }

    private var timerRow: some View {
        let t = IslandTimer(running: timer.running, remaining: timer.remaining, total: timer.totalSeconds, finished: timer.finished)
        return HStack(spacing: 10) {
            Image(systemName: "timer").font(.system(size: 14, weight: .bold)).foregroundStyle(st.accent)
            Text(t.text).font(st.digits(22)).monospacedDigit().foregroundStyle(st.text)
                .contentTransition(.numericText(countsDown: true))
                .animation(Motion.anim(Motion.value), value: t.seconds)
            Text(timer.finished ? "selesai!" : (timer.running ? (timer.label ?? "fokus") : (t.active ? "dijeda" : "siap?")))
                .font(st.font(11, bold: true)).foregroundStyle(st.soft).lineLimit(1)
            Spacer(minLength: 4)
            IslandIconButton(symbol: timer.running ? "pause.fill" : "play.fill", fill: st.accent, ink: .black,
                             help: timer.running ? "Jeda" : "Mulai") { timer.running ? timer.pause() : timer.start() }
            IslandIconButton(symbol: "arrow.counterclockwise", fill: st.row, ink: st.text, help: "Reset") { timer.reset() }
        }
    }

    /// Developer: kabar PM terakhir. Lainnya: jadwal berikutnya.
    @ViewBuilder private var info: some View {
        if center.profile.isDeveloper, let m = center.latestPM {
            row(symbol: "bubble.left.fill", color: st.color(.pmMessage),
                title: m.kind == "reply" ? "Balasan PM" : (m.title.isEmpty ? "Kabar PM" : m.title),
                detail: PMReplyParser.snippet(m.body.isEmpty ? m.title : m.body, max: 90),
                trailing: msgs.isNew(m) ? "baru" : AuditStore.timeFmt.string(from: m.at)) { center.openMessage(m.id) }
        } else if let n = center.next {
            row(symbol: "calendar", color: st.color(.schedule), title: "Jadwal berikutnya",
                detail: "\(AuditStore.timeFmt.string(from: n.start)) · \(n.title)", trailing: nil, action: nil)
        }
    }

    private var alerts: some View {
        let list = center.alerts
        return VStack(alignment: .leading, spacing: 0) {
            Text("Perlu perhatian (\(list.count))").font(st.font(10.5, bold: true)).foregroundStyle(st.soft)
                .frame(height: G.alertHeader, alignment: .topLeading)
            ForEach(list.prefix(IslandRules.maxAlertRows)) { e in
                HStack(spacing: 8) {
                    Image(systemName: e.kind.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(st.color(e.kind)).frame(width: 18)
                    (Text(e.title).font(st.font(11.5, bold: true)).foregroundColor(st.text)
                        + Text("  " + e.detail).font(st.font(11)).foregroundColor(st.soft))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if e.kind.sticky && !center.dismissed.contains(e.id) {
                        IslandIconButton(symbol: "xmark", fill: st.row, ink: st.soft, size: 18,
                                         help: "Abaikan di island (popup tetap ada)") { center.dismiss(e) }
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(st.soft)
                }
                .padding(.horizontal, 8)
                .frame(height: G.alertRow - 4)
                .background(RoundedRectangle(cornerRadius: st.comic ? 0 : 9, style: .continuous).fill(st.row))
                .frame(height: G.alertRow)
                .contentShape(Rectangle())
                .onTapGesture { center.perform(e) }
                .pointingHand()
                .help(e.kind == .conflict ? "Buka PR" : (e.kind == .agent ? "Buka pane" : "Buka"))
            }
            if list.count > IslandRules.maxAlertRows {
                Text("+\(list.count - IslandRules.maxAlertRows) lagi").font(st.font(10.5, bold: true)).foregroundStyle(st.soft)
                    .frame(height: G.alertRow)
            }
        }
    }

    private func row(symbol: String, color: Color, title: String, detail: String, trailing: String?,
                     action: (() -> Void)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(color)
                .frame(width: 28, height: 28).background(Circle().fill(color.opacity(0.18)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(st.font(12, bold: true)).foregroundStyle(st.text).lineLimit(1)
                Text(detail).font(st.font(10.5)).foregroundStyle(st.soft).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let trailing { chip(trailing) }
        }
        .contentShape(Rectangle())
        .onTapGesture { action?() }
    }

    private func chip(_ t: String) -> some View {
        Text(t).font(st.font(10, bold: true)).foregroundStyle(st.text).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(st.row))
    }
}

struct IslandBar: View {
    let fraction: Double
    let st: IslandStyle
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule().fill(LinearGradient(colors: [st.accent, st.accent2], startPoint: .leading, endPoint: .trailing))
                    .frame(width: fraction > 0 ? max(6, g.size.width * min(fraction, 1)) : 0)
            }
        }
        .frame(height: 6)
        .animation(Motion.anim(Motion.value), value: fraction)
    }
}

struct IslandIconButton: View {
    let symbol: String
    let fill: Color
    let ink: Color
    var size: CGFloat = 28
    var help = ""
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.4, weight: .heavy)).foregroundStyle(ink)
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
                .scaleEffect(hover ? 1.08 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .trackHover($hover)
        .pointingHand()
        .help(help)
    }
}
