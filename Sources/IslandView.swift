import SwiftUI
import AppKit

// MARK: - Dynamic Island: tampilan
//
// Pil selalu hitam pekat tanpa garis tepi atau bayangan berwarna, di semua tema (tema hanya mengganti aksen pada
// ikon, progres dan tombol, plus huruf Komik). Dengan notch: tepi atas rata menempel di tepi layar dengan lengkung
// "bahu" cekung di kedua sudut atas, jadi pil terlihat satu benda dengan notch fisik. Tanpa notch: kapsul mengambang.
// Gerak: satu morph pegas untuk lebar/tinggi/radius; isi tiap keadaan berukuran tetap (ukuran tujuan) dan
// "terungkap" oleh bentuk yang tumbuh, masuk dengan blur+scale+opacity bertahap, keluar lebih cepat. Kejadian baru:
// pil memantul sedikit. "Reduce motion" mematikan semuanya. Tidak ada animasi berulang saat diam: detik timer hanya
// berubah saat timer jalan, jam hanya diperbarui tiap menit.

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
    /// Teks utama, sekunder (abu lembut), keterangan kecil, dan isi permukaan (tombol / baris) di atas hitam.
    let text = Color.white
    let soft = Color(white: 0.64)
    let faint = Color(white: 0.44)
    let fill = Color.white.opacity(0.09)

    /// Judul (SF Pro semibold; Komik: huruf komik).
    func title(_ size: CGFloat) -> Font { comic ? Comic.title(size + 1) : .system(size: size, weight: .semibold) }
    /// Isi / keterangan (SF Pro regular).
    func body(_ size: CGFloat) -> Font { comic ? Comic.bold(size + 0.5) : .system(size: size, weight: .regular) }
    /// Label kecil, chip, angka kecil (SF Pro semibold).
    func label(_ size: CGFloat) -> Font { comic ? Comic.bold(size + 0.5) : .system(size: size, weight: .semibold) }
    /// Angka timer / jam (SF Rounded).
    func digits(_ size: CGFloat) -> Font {
        comic ? Comic.title(size + 2) : .system(size: size, weight: .semibold, design: .rounded)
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

/// Animasi island (semuanya nil / identity saat "Reduce motion").
enum IslandMotion {
    /// Satu pegas untuk lebar, tinggi, dan radius bersamaan (sedikit overshoot).
    static let morph = Animation.spring(response: 0.46, dampingFraction: 0.76)
    /// Isi masuk: sedikit tertunda supaya bentuk sempat tumbuh dulu.
    static let contentIn = Animation.spring(response: 0.4, dampingFraction: 0.88).delay(0.07)
    /// Isi keluar: lebih cepat dari masuknya.
    static let contentOut = Animation.easeIn(duration: 0.12)
    /// Jeda antar bagian kartu besar.
    static let stagger: Double = 0.045

    /// Masuk: blur + scale + opacity. Keluar: sama, lebih cepat.
    static var reveal: AnyTransition {
        guard !Motion.reduced else { return .identity }
        return .asymmetric(insertion: .modifier(active: IslandReveal(p: 0), identity: IslandReveal(p: 1)).animation(contentIn),
                           removal: .modifier(active: IslandReveal(p: 0), identity: IslandReveal(p: 1)).animation(contentOut))
    }
    /// Wadah kartu besar: hanya opacity (bagian-bagiannya masuk bertahap sendiri).
    static var fade: AnyTransition {
        guard !Motion.reduced else { return .identity }
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18)), removal: .opacity.animation(contentOut))
    }
}

/// p = 0 tersembunyi (blur, sedikit kecil, transparan), 1 tampil.
struct IslandReveal: ViewModifier, Animatable {
    var p: Double
    var animatableData: Double {
        get { p }
        set { p = newValue }
    }
    func body(content: Content) -> some View {
        content
            .opacity(p)
            .blur(radius: (1 - p) * 7)
            .scaleEffect(0.9 + 0.1 * p, anchor: .top)
    }
}

private struct IslandStillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Render offscreen: isi langsung tampil penuh (tanpa animasi masuk bertahap).
    var islandStill: Bool {
        get { self[IslandStillKey.self] }
        set { self[IslandStillKey.self] = newValue }
    }
}

/// Bagian kartu besar masuk bertahap (urutan `index`).
private struct IslandStagger: ViewModifier {
    let index: Int
    @Environment(\.islandStill) private var still
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .modifier(IslandReveal(p: shown || still || Motion.reduced ? 1 : 0))
            .onAppear {
                guard !still, !Motion.reduced else { return }
                withAnimation(IslandMotion.contentIn.delay(IslandMotion.stagger * Double(index))) { shown = true }
            }
    }
}

extension View {
    fileprivate func islandStagger(_ i: Int) -> some View { modifier(IslandStagger(index: i)) }
}

// MARK: - Bentuk

/// Bentuk pil: dengan `shoulder` > 0 tepi atas rata selebar penuh dan kedua sudut atas melengkung ke dalam (seperti
/// notch MacBook); tanpa itu sudut atas cembung `top`. Sudut bawah (dan atas, tanpa notch) kontinu: kurva mulai lebih
/// jauh dari sudut daripada busur lingkaran, jadi lengkungnya halus. Ketiga radius ikut beranimasi.
struct IslandShape: Shape {
    var shoulder: CGFloat
    var top: CGFloat
    var bottom: CGFloat

    init(_ s: IslandSize) {
        shoulder = s.shoulder
        top = s.topRadius
        bottom = s.bottomRadius
    }

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(shoulder, AnimatablePair(top, bottom)) }
        set { shoulder = newValue.first; top = newValue.second.first; bottom = newValue.second.second }
    }

    /// Sudut kontinu: kurva mulai `reach` × radius dari sudut, titik kendali `pull` ke arah sudut.
    private static let reach: CGFloat = 1.28
    private static let pull: CGFloat = 0.66

    private static func toward(_ a: CGPoint, _ c: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (c.x - a.x) * t, y: a.y + (c.y - a.y) * t)
    }

    private static func corner(_ p: inout Path, _ a: CGPoint, _ c: CGPoint, _ b: CGPoint) {
        p.addLine(to: a)
        p.addCurve(to: b, control1: toward(a, c, pull), control2: toward(b, c, pull))
    }

    func path(in r: CGRect) -> Path {
        let s = max(0, min(shoulder, r.width / 4, r.height / 2))
        let x0 = r.minX + s, x1 = r.maxX - s
        let w = x1 - x0, h = r.height
        let t = s > 0 ? 0 : max(0, min(top * Self.reach, w / 2, h / 2))
        let b = max(0, min(bottom * Self.reach, w / 2, h - max(s, t)))
        let (minY, maxY) = (r.minY, r.maxY)
        var p = Path()
        if s > 0 {
            // Tepi atas rata, bahu cekung kanan, sisi kanan, bawah, sisi kiri, bahu cekung kiri.
            let k: CGFloat = 0.6
            p.move(to: CGPoint(x: r.minX, y: minY))
            p.addLine(to: CGPoint(x: r.maxX, y: minY))
            p.addCurve(to: CGPoint(x: x1, y: minY + s), control1: CGPoint(x: r.maxX - s * k, y: minY),
                       control2: CGPoint(x: x1, y: minY + s * (1 - k)))
            Self.corner(&p, CGPoint(x: x1, y: maxY - b), CGPoint(x: x1, y: maxY), CGPoint(x: x1 - b, y: maxY))
            Self.corner(&p, CGPoint(x: x0 + b, y: maxY), CGPoint(x: x0, y: maxY), CGPoint(x: x0, y: maxY - b))
            p.addLine(to: CGPoint(x: x0, y: minY + s))
            p.addCurve(to: CGPoint(x: r.minX, y: minY), control1: CGPoint(x: x0, y: minY + s * (1 - k)),
                       control2: CGPoint(x: r.minX + s * k, y: minY))
        } else {
            p.move(to: CGPoint(x: x0 + t, y: minY))
            Self.corner(&p, CGPoint(x: x1 - t, y: minY), CGPoint(x: x1, y: minY), CGPoint(x: x1, y: minY + t))
            Self.corner(&p, CGPoint(x: x1, y: maxY - b), CGPoint(x: x1, y: maxY), CGPoint(x: x1 - b, y: maxY))
            Self.corner(&p, CGPoint(x: x0 + b, y: maxY), CGPoint(x: x0, y: maxY), CGPoint(x: x0, y: maxY - b))
            Self.corner(&p, CGPoint(x: x0, y: minY + t), CGPoint(x: x0, y: minY), CGPoint(x: x0 + t, y: minY))
        }
        p.closeSubpath()
        return p
    }
}

// MARK: - Pil

struct IslandView: View {
    @ObservedObject var center: IslandCenter
    @ObservedObject var timer: TimerStore
    @ObservedObject var audit: AuditStore
    @ObservedObject var tm = ThemeManager.shared
    @ObservedObject var msgs = PMMessageStore.shared
    /// Render offscreen: tema tertentu, bukan tema aktif.
    var kindOverride: ThemeKind? = nil

    private typealias G = IslandGeometry
    private var st: IslandStyle { IslandStyle(kind: kindOverride ?? tm.kind) }
    private var notch: NSSize? { center.screen.notch }

    var body: some View {
        let s = center.size
        let shape = IslandShape(s)
        let raised = center.mode != .compact
        VStack(spacing: 0) {
            strip
            main(s)
        }
        .padding(.horizontal, s.shoulder)
        .frame(width: s.width, height: s.height, alignment: .top)
        .clipShape(shape)
        // Bayangan hitam lembut hanya saat terbuka (memisahkan kartu dari isi layar); tanpa garis tepi.
        .background(shape.fill(Color.black).shadow(color: .black.opacity(raised ? 0.32 : 0), radius: 16, x: 0, y: 8))
        .contentShape(shape)
        .background(HoverSense { on in center.setHover(on) })
        .keyframeAnimator(initialValue: 0.0, trigger: Motion.reduced ? 0 : center.bounce) { v, k in
            v.scaleEffect(x: 1 + k * 0.045, y: 1 + k * 0.1, anchor: .top)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(1, duration: 0.11)
                SpringKeyframe(0, duration: 0.5, spring: Spring(response: 0.34, dampingRatio: 0.55))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .animation(Motion.anim(IslandMotion.morph), value: s)
        .animation(Motion.anim(IslandMotion.morph), value: center.mode)
    }

    // MARK: Baris atas: di samping notch (dengan notch) / pil kompak dan baris tanggal (tanpa notch)

    @ViewBuilder private var strip: some View {
        let large = center.mode == .large
        if let n = notch {
            ZStack {
                if large {
                    sides(n) { header.left } right: { header.right }
                        .transition(IslandMotion.reveal)
                } else {
                    sides(n) { left(center.compact.left) } right: { right(center.compact.right) }
                        .transition(IslandMotion.reveal)
                }
            }
            .frame(height: n.height)
            .contentShape(Rectangle())
            .onTapGesture { if !large { center.pin() } }
        } else if center.mode == .compact {
            let c = center.compact
            HStack(spacing: 8) {
                left(c.left)
                Spacer(minLength: 6)
                right(c.right)
            }
            .padding(.horizontal, 12)
            .frame(width: center.size.width, height: center.size.height)
            .contentShape(Rectangle())
            .onTapGesture { center.pin() }
            .transition(IslandMotion.reveal)
        } else if large {
            HStack(spacing: 8) {
                header.left
                Spacer(minLength: 8)
                header.right
            }
            .padding(.horizontal, G.largePadH)
            .padding(.top, 6)
            .frame(width: center.size.body, height: G.headerHeight)
            .transition(IslandMotion.reveal)
        }
    }

    /// Isi kiri dan kanan notch; lebar sisi ikut lebar pil (isi bergeser keluar saat pil melebar).
    private func sides<L: View, R: View>(_ n: NSSize, @ViewBuilder left: () -> L, @ViewBuilder right: () -> R) -> some View {
        HStack(spacing: 0) {
            left().padding(.leading, center.mode == .compact ? 12 : 16).frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: n.width)
            right().padding(.trailing, center.mode == .compact ? 12 : 16).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    // MARK: Isi utama per keadaan (ukuran tetap = ukuran tujuan; bentuk yang tumbuh mengungkapnya)

    @ViewBuilder private func main(_ s: IslandSize) -> some View {
        switch center.mode {
        case .compact:
            EmptyView()
        case .expanded:
            if let e = center.banner {
                banner(e)
                    .padding(.top, notch == nil ? 3 : 0)
                    .frame(width: s.body)
                    .id(e.id)
                    .transition(IslandMotion.reveal)
            }
        case .large:
            IslandLargeView(center: center, timer: timer, audit: audit, msgs: msgs, st: st)
                .frame(width: s.body)
                .transition(IslandMotion.fade)
        }
    }

    // MARK: Kompak: ikon status kiri, angka kanan

    @ViewBuilder private func left(_ l: IslandLeft) -> some View {
        switch l {
        case .none: EmptyView()
        case let .task(id, title, count, revision):
            HStack(spacing: 6) {
                Image(systemName: revision ? "arrow.triangle.2.circlepath" : "play.fill")
                    .font(.system(size: 7, weight: .heavy)).foregroundStyle(.black)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(revision ? RevisiColor.classic : st.accent))
                Text("#\(id)").font(st.label(12.5)).foregroundStyle(st.text).lineLimit(1).fixedSize()
                if count > 1 { Text("+\(count - 1)").font(st.label(11)).foregroundStyle(st.faint).fixedSize() }
            }
            .help("#\(id) \(title)")
        case .timer:
            Image(systemName: "timer").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(st.accent)
        case let .schedule(title, start):
            HStack(spacing: 5) {
                Image(systemName: "calendar").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(st.accent2)
                Text(AuditStore.timeFmt.string(from: start)).font(st.label(12.5)).foregroundStyle(st.text).fixedSize()
            }
            .help(title)
        }
    }

    @ViewBuilder private func right(_ r: IslandRight) -> some View {
        switch r {
        case .none: EmptyView()
        case let .timer(seconds, running):
            HStack(spacing: 4) {
                if !running { Image(systemName: "pause.fill").font(.system(size: 8, weight: .heavy)).foregroundStyle(st.faint) }
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                    .font(st.digits(13.5)).monospacedDigit().foregroundStyle(running ? st.accent : st.soft)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.anim(Motion.value), value: seconds)
                    .fixedSize()
            }
        case .clock:
            TimelineView(.everyMinute) { ctx in
                Text(AuditStore.timeFmt.string(from: ctx.date)).font(st.digits(13)).monospacedDigit().foregroundStyle(st.soft).fixedSize()
            }
        }
    }

    // MARK: Kartu besar: baris atas (tanggal kiri, progres hari ini kanan)

    private var header: (left: AnyView, right: AnyView) {
        let today = audit.items(on: DaySelection.shared.today).filter { !$0.isCancelled }
        let done = today.filter(\.isDone).count
        let frac = today.isEmpty ? 0 : Double(done) / Double(today.count)
        let left = Text(IslandLargeView.dayFmt.string(from: Date())).font(st.label(12.5)).foregroundStyle(st.soft)
            .lineLimit(1).fixedSize()
        let right = HStack(spacing: 6) {
            IslandRing(fraction: frac, st: st, size: 14, line: 2.6)
            (Text("\(done)").foregroundColor(st.text) + Text("/\(today.count) selesai").foregroundColor(st.soft))
                .font(st.label(12)).monospacedDigit().lineLimit(1).fixedSize()
        }
        .help("Tugas selesai hari ini")
        return (AnyView(left), AnyView(right))
    }

    // MARK: Melebar: satu kejadian

    private func banner(_ e: IslandEvent) -> some View {
        let col = st.color(e.kind)
        return HStack(spacing: 12) {
            Image(systemName: e.kind.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(col)
                .frame(width: 34, height: 34).background(Circle().fill(col.opacity(0.2)))
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(st.title(13.5)).foregroundStyle(st.text).lineLimit(1)
                Text(e.detail).font(st.body(12)).foregroundStyle(st.soft).lineLimit(1)
            }
            Spacer(minLength: 6)
            if center.bannerExtra > 0 {
                Text("+\(center.bannerExtra)").font(st.label(11)).foregroundStyle(st.soft).fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(st.fill))
            }
            if e.kind.sticky {
                Text("Buka").font(st.label(12)).foregroundStyle(.black).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 6).background(Capsule().fill(col))
            }
        }
        .padding(.horizontal, 18)
        .frame(height: G.bannerHeight)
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

    static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "EEE, d MMM"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: G.largeSpacing) {
            task.frame(height: G.taskHeight, alignment: .top).islandStagger(0)
            timerRow.frame(height: G.timerHeight).islandStagger(1)
            if center.hasInfo { info.frame(height: G.infoHeight, alignment: .top).islandStagger(2) }
            if !center.alerts.isEmpty { alerts.islandStagger(3) }
        }
        .padding(.horizontal, G.largePadH)
        .padding(.top, G.largePadTop)
        .padding(.bottom, G.largePadBottom)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func caption(_ t: String) -> some View {
        Text(t.uppercased()).font(st.label(10.5)).tracking(0.6).foregroundStyle(st.faint).lineLimit(1)
    }

    // Tugas berjalan: judul boleh 2 baris
    private var task: some View {
        let running = audit.running
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let t = running.first {
                    caption(t.isRevision ? "Revisi berjalan" : "Sedang dikerjakan")
                    if let m = audit.elapsedMin(t) {
                        Text("· " + (m == 0 ? "<1m" : AuditStore.duration(m))).font(st.label(10.5)).foregroundStyle(st.faint).fixedSize()
                    }
                } else {
                    caption("Tugas")
                }
                Spacer(minLength: 6)
                if running.count > 1 {
                    Text("+\(running.count - 1) lagi").font(st.label(10.5)).foregroundStyle(st.soft).fixedSize()
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(st.fill))
                }
            }
            HStack(alignment: .top, spacing: 10) {
                if let t = running.first {
                    Image(systemName: t.isRevision ? "arrow.triangle.2.circlepath" : "play.fill")
                        .font(.system(size: 8.5, weight: .heavy)).foregroundStyle(.black)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(t.isRevision ? RevisiColor.classic : st.accent))
                        .padding(.top, 0.5)
                    (Text("#\(t.id)  ").foregroundColor(st.faint) + Text(t.task).foregroundColor(st.text))
                        .font(st.title(15)).lineLimit(2).lineSpacing(1).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(st.faint)
                        .frame(width: 20, height: 20)
                    Text("Tidak ada tugas berjalan").font(st.title(15)).foregroundStyle(st.soft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let t = running.first { center.openTask(t.id) } }
        .help(running.first.map { "Buka detail #\($0.id)" } ?? "")
    }

    // Timer besar + tombol bulat
    private var timerRow: some View {
        let t = IslandTimer(running: timer.running, remaining: timer.remaining, total: timer.totalSeconds, finished: timer.finished)
        let state = timer.finished ? "Selesai" : (timer.running ? "Fokus" : (t.active ? "Dijeda" : "Timer"))
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                caption(state)
                Text(t.text).font(st.digits(34)).monospacedDigit()
                    .foregroundStyle(timer.running ? st.text : st.soft)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(Motion.anim(Motion.value), value: t.seconds)
                    .lineLimit(1).fixedSize()
            }
            Spacer(minLength: 6)
            IslandIconButton(symbol: timer.running ? "pause.fill" : "play.fill", fill: st.accent, ink: .black, size: 40,
                             help: timer.running ? "Jeda" : "Mulai") { timer.running ? timer.pause() : timer.start() }
            IslandIconButton(symbol: "arrow.counterclockwise", fill: st.fill, ink: st.text, size: 40, help: "Reset") { timer.reset() }
        }
    }

    /// Developer: kabar PM terakhir. Lainnya: jadwal berikutnya.
    @ViewBuilder private var info: some View {
        if center.profile.isDeveloper, let m = center.latestPM {
            row(symbol: "bubble.left.fill", color: st.color(.pmMessage),
                title: m.kind == "reply" ? "Balasan PM" : (m.title.isEmpty ? "Kabar PM" : m.title),
                detail: PMReplyParser.snippet(m.body.isEmpty ? m.title : m.body, max: 140),
                trailing: msgs.isNew(m) ? "baru" : AuditStore.timeFmt.string(from: m.at), fresh: msgs.isNew(m)) { center.openMessage(m.id) }
                .help("Buka kabar PM")
        } else if let n = center.next {
            row(symbol: "calendar", color: st.color(.schedule), title: n.title,
                detail: "Jadwal berikutnya", trailing: AuditStore.timeFmt.string(from: n.start), fresh: false, action: nil)
        }
    }

    private var alerts: some View {
        let list = center.alerts
        return VStack(alignment: .leading, spacing: 0) {
            caption("Perlu perhatian · \(list.count)")
                .frame(height: G.alertHeader, alignment: .topLeading)
            ForEach(list.prefix(IslandRules.maxAlertRows)) { e in
                let col = st.color(e.kind)
                HStack(spacing: 10) {
                    Image(systemName: e.kind.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(col)
                        .frame(width: 22, height: 22).background(Circle().fill(col.opacity(0.2)))
                    (Text(e.title).font(st.label(12.5)).foregroundColor(st.text)
                        + Text("   " + e.detail).font(st.body(12)).foregroundColor(st.soft))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if e.kind.sticky && !center.dismissed.contains(e.id) {
                        IslandIconButton(symbol: "xmark", fill: st.fill, ink: st.soft, size: 20,
                                         help: "Abaikan di island (popup tetap ada)") { center.dismiss(e) }
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(st.faint)
                }
                .padding(.leading, 6).padding(.trailing, 10)
                .frame(height: G.alertRow - 6)
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.white.opacity(0.065)))
                .frame(height: G.alertRow)
                .contentShape(Rectangle())
                .onTapGesture { center.perform(e) }
                .pointingHand()
                .help(e.kind == .conflict ? "Buka PR" : (e.kind == .agent ? "Buka pane" : "Buka"))
            }
            if list.count > IslandRules.maxAlertRows {
                Text("+\(list.count - IslandRules.maxAlertRows) lagi").font(st.label(11)).foregroundStyle(st.soft)
                    .frame(height: G.alertRow)
            }
        }
    }

    private func row(symbol: String, color: Color, title: String, detail: String, trailing: String?, fresh: Bool,
                     action: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                .frame(width: 30, height: 30).background(Circle().fill(color.opacity(0.18)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(st.title(13)).foregroundStyle(st.text).lineLimit(1)
                    Spacer(minLength: 4)
                    if let trailing {
                        Text(trailing).font(st.label(11)).monospacedDigit().foregroundStyle(fresh ? color : st.faint).fixedSize()
                    }
                }
                Text(detail).font(st.body(12)).foregroundStyle(st.soft).lineLimit(2).lineSpacing(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { action?() }
    }
}

/// Cincin progres kecil (aksen tema).
struct IslandRing: View {
    let fraction: Double
    let st: IslandStyle
    var size: CGFloat = 14
    var line: CGFloat = 2.5
    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.16), lineWidth: line)
            Circle().trim(from: 0, to: max(0, min(fraction, 1)))
                .stroke(st.accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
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
            Image(systemName: symbol).font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(ink)
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
                .brightness(hover ? 0.08 : 0)
                .scaleEffect(hover ? 1.06 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .trackHover($hover)
        .pointingHand()
        .help(help)
    }
}
