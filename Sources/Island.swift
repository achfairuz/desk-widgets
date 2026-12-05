import AppKit
import SwiftUI
import Combine

// MARK: - Dynamic Island: keadaan + panel (aturan di IslandModel.swift, tampilan di IslandView.swift)

/// Menggabungkan store/watcher yang sudah ada menjadi keadaan island. Hanya berlangganan @Published; satu-satunya
/// timer adalah satu-kali (kembali kompak setelah melebar, jeda hover), jadi tidak ada kerja saat diam.
@MainActor
final class IslandCenter: ObservableObject {
    @Published private(set) var mode: IslandMode = .compact
    @Published private(set) var size = IslandSize(width: 96, height: 24, topRadius: 12, bottomRadius: 12)
    @Published private(set) var screen = IslandScreen(frame: NSRect(x: 0, y: 0, width: 1470, height: 956), menuBarHeight: 24)
    /// Kejadian sementara terakhir (melebar beberapa detik) + jumlah kejadian lain yang datang bersamaan.
    @Published private(set) var transient: IslandEvent?
    @Published private(set) var transientExtra = 0
    /// Pertanyaan PM + agent menunggu (semua, juga yang diabaikan di island).
    @Published private(set) var sticky: [IslandEvent] = []
    @Published private(set) var conflicts: [IslandEvent] = []
    @Published private(set) var next: IslandUpcoming?
    /// Lengket yang diabaikan dari kartu besar: tidak melebarkan lagi (tetap di daftar).
    @Published private(set) var dismissed: Set<String> = []
    @Published private(set) var profile: ProfileKind
    @Published private(set) var timerActive = false
    /// Naik tiap kejadian baru: pil memantul sedikit sebelum melebar (IslandView).
    @Published private(set) var bounce = 0

    let timer: TimerStore
    let audit: AuditStore
    let timeline: TimelineStore?

    /// Dipanggil saat ukuran pil berubah (panel menyesuaikan bingkainya).
    var onLayout: (() -> Void)?

    private var hover = false
    private var pinned = false
    private var transientUntil: Date?
    private var collapseWork: DispatchWorkItem?
    private var hoverWork: DispatchWorkItem?
    private var subs = Set<AnyCancellable>()
    private var started = false
    // Keadaan sebelumnya untuk mendeteksi kejadian baru (nil = belum ada patokan, kejadian pertama diabaikan).
    private var lastItems: [AuditItem]?
    private var knownMessages: Set<String>?
    private var lastConflicts: [String: [String]]?
    private var wasFinished = false
    private var notifiedSchedule: Set<String> = []

    init(timer: TimerStore, audit: AuditStore, timeline: TimelineStore?, profile: ProfileKind? = nil) {
        self.timer = timer
        self.audit = audit
        self.timeline = timeline
        self.profile = profile ?? ProfileState.shared.kind
    }

    var stickyActive: [IslandEvent] { sticky.filter { !dismissed.contains($0.id) } }
    /// Isi baris "melebar": peringatan lengket dulu, lalu kejadian sementara.
    var banner: IslandEvent? { stickyActive.first ?? transient }
    var bannerExtra: Int { stickyActive.isEmpty ? transientExtra : stickyActive.count - 1 }
    /// Peringatan di kartu besar.
    var alerts: [IslandEvent] { sticky + conflicts }
    var latestPM: PMMessage? { profile.isDeveloper ? PMMessageStore.shared.messages.first : nil }

    var islandTimer: IslandTimer {
        IslandTimer(running: timer.running, remaining: timer.remaining, total: timer.totalSeconds, finished: timer.finished)
    }

    var compact: (left: IslandLeft, right: IslandRight) {
        IslandRules.compact(running: audit.running, timer: islandTimer, next: next, profile: profile, now: Date())
    }

    /// Kartu besar punya baris info: kabar PM terakhir (developer) atau jadwal berikutnya (lainnya).
    var hasInfo: Bool { profile.isDeveloper ? latestPM != nil : next != nil }

    // MARK: Mulai / berhenti

    func start() {
        guard !started else { return }
        started = true
        let main = DispatchQueue.main      // @Published memanggil sink sebelum nilainya tersimpan: baca setelahnya
        ProfileState.shared.$kind.removeDuplicates().receive(on: main).sink { [weak self] p in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.profile = p
                self.stickyChanged()
                self.updateConflicts()
                self.refresh()
            }
        }.store(in: &subs)
        audit.$items.receive(on: main).sink { [weak self] items in
            MainActor.assumeIsolated { self?.itemsChanged(items) }
        }.store(in: &subs)
        timer.$finished.removeDuplicates().receive(on: main).sink { [weak self] f in
            MainActor.assumeIsolated { self?.timerFinished(f) }
        }.store(in: &subs)
        // Detik timer tidak perlu di sini (view membaca TimerStore langsung); cukup perubahan aktif/tidak.
        Publishers.CombineLatest3(timer.$running, timer.$remaining, timer.$totalSeconds).receive(on: main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let a = self.islandTimer.active
                if a != self.timerActive { self.timerActive = a; self.refresh() }
            }
        }.store(in: &subs)
        PMMessageStore.shared.$messages.receive(on: main).sink { [weak self] m in
            MainActor.assumeIsolated { self?.messagesChanged(m) }
        }.store(in: &subs)
        PMDialogWatcher.shared.$dialog.receive(on: main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stickyChanged() }
        }.store(in: &subs)
        AgentAttentionWatcher.shared.$alerts.receive(on: main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stickyChanged() }
        }.store(in: &subs)
        PRConflictWatcher.shared.$byItem.receive(on: main).sink { [weak self] m in
            MainActor.assumeIsolated { self?.conflictsChanged(m) }
        }.store(in: &subs)
        timeline?.$events.combineLatest(timeline!.$now).receive(on: main).sink { [weak self] e, now in
            MainActor.assumeIsolated { self?.scheduleChanged(e, now: now) }
        }.store(in: &subs)
        refresh()
    }

    func stop() {
        started = false
        subs.removeAll()
        collapseWork?.cancel(); hoverWork?.cancel()
        lastItems = nil; knownMessages = nil; lastConflicts = nil
        transient = nil; transientUntil = nil; hover = false; pinned = false
    }

    // MARK: Sumber data

    private func itemsChanged(_ items: [AuditItem]) {
        defer { lastItems = items; updateConflicts(); refresh() }
        guard let old = lastItems else { return }
        push(IslandRules.taskEvents(old: old, new: items))
    }

    private func timerFinished(_ f: Bool) {
        defer { wasFinished = f }
        if let e = IslandRules.timerEvent(wasFinished: wasFinished, finished: f, label: timer.label, total: timer.totalSeconds, now: Date()) {
            push([e])
        }
    }

    private func messagesChanged(_ m: [PMMessage]) {
        defer { knownMessages = (knownMessages ?? []).union(m.map(\.id)) }
        guard let known = knownMessages else { return }
        push(IslandRules.messageEvents(known: known, messages: m))
    }

    private func conflictsChanged(_ m: [String: [String]]) {
        defer { lastConflicts = m; updateConflicts() }
        guard let old = lastConflicts else { return }
        push(IslandRules.conflictEvents(old: old, new: m))
    }

    private func updateConflicts() {
        let list = profile.isDeveloper ? IslandRules.conflictAlerts(audit.items, PRConflictWatcher.shared.conflicts) : []
        if list != conflicts { conflicts = list; refresh() }
    }

    private func stickyChanged() {
        let list = IslandRules.stickyEvents(dialog: PMDialogWatcher.shared.dialog, agents: AgentAttentionWatcher.shared.alerts, profile: profile)
        guard list != sticky else { return }
        sticky = list
        dismissed.formIntersection(list.map(\.id))     // dialog baru dengan id yang sama tidak mungkin; bersihkan sisa
        refresh()
    }

    private func scheduleChanged(_ events: [TimelineEvent], now: Date) {
        let n = IslandRules.nextUpcoming(events, now: Date())
        if n != next { next = n; refresh() }
        if allows(.schedule), let e = IslandRules.scheduleEvent(n, now: Date(), notified: notifiedSchedule) {
            notifiedSchedule.insert(n!.id)
            push([e])
        }
    }

    private func allows(_ k: IslandKind) -> Bool { IslandRules.allows(k, profile) }

    // MARK: Keadaan

    /// Kejadian baru: melebar `expandSeconds` lalu kembali kompak (kejadian lengket diatur stickyChanged).
    func push(_ events: [IslandEvent]) {
        let ok = events.filter { allows($0.kind) && !$0.kind.sticky }
        guard let last = ok.last else { return }
        transient = last
        transientExtra = ok.count - 1
        bounce &+= 1
        transientUntil = Date().addingTimeInterval(IslandRules.expandSeconds)
        collapseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.transientUntil = nil
            self.refresh()
        }
        collapseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + IslandRules.expandSeconds, execute: w)
        refresh()
    }

    /// Hover masuk tertunda ±120 ms (lewat sebentar ke menu bar tidak membuka kartu), keluar dengan tenggang ±300 ms
    /// (keluar-masuk tepi pil tidak membuat kartu berkedip).
    func setHover(_ on: Bool) {
        hoverWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.hover != on || (!on && self.pinned) else { return }
            self.hover = on
            if !on { self.pinned = false }
            self.refresh()
        }
        hoverWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (on ? IslandRules.hoverIn : IslandRules.hoverOut), execute: w)
    }

    /// Klik pil kompak / melebar: langsung kartu besar.
    func pin() {
        pinned = true
        refresh()
    }

    func dismiss(_ e: IslandEvent) {
        dismissed.insert(e.id)
        refresh()
    }

    func setScreen(_ s: IslandScreen) {
        guard s != screen else { return }
        screen = s
        refresh()
    }

    func refresh() {
        let m = IslandRules.mode(hover: hover, pinned: pinned, sticky: stickyActive, transientUntil: transientUntil, now: Date())
        let c = compact
        let empty = c.left == .none && c.right == .none
        let s = IslandGeometry.size(m, empty: empty, screen: screen,
                                    largeHeight: IslandGeometry.largeHeight(info: hasInfo, alerts: alerts.count))
        if m != mode { mode = m }
        if m == .compact, transientUntil == nil, transient != nil { transient = nil }
        if s != size {
            size = s
            onLayout?()
        }
    }

    // MARK: Aksi (memakai aksi yang sudah ada)

    func perform(_ e: IslandEvent) {
        switch e.kind {
        case .pmDialog: PMDialogWatcher.shared.reopen()
        case .agent:
            if let a = AgentAttentionWatcher.shared.alerts.first(where: { $0.id == e.target }) { AgentAttentionWatcher.shared.open(a) }
        case .conflict:
            if let pr = e.target, let u = AuditDetail.prURL(pr) { NSWorkspace.shared.open(u) }
        case .pmMessage:
            if let id = e.target { PMMessagePopup.open(id) }
        case .taskStatus:
            if let id = e.target { AuditDetail.shared.open(id) }
        case .timerDone, .schedule:
            pin(); return
        }
        if !e.kind.sticky, transient?.id == e.id { transientUntil = nil; transient = nil; refresh() }
    }

    func openTask(_ id: String) { AuditDetail.shared.open(id) }
    func openMessage(_ id: String) { PMMessagePopup.open(id) }

    /// Hanya render offscreen / selftest: keadaan tetap tanpa berlangganan.
    func preview(mode m: IslandMode, transient t: IslandEvent?, sticky s: [IslandEvent], conflicts c: [IslandEvent],
                 next n: IslandUpcoming?, screen sc: IslandScreen) {
        transient = t; sticky = s; conflicts = c; next = n; screen = sc
        timerActive = islandTimer.active
        hover = m == .large
        transientUntil = m == .expanded ? Date().addingTimeInterval(3600) : nil
        refresh()
    }
}

// MARK: - Panel

/// Panel tanpa bingkai, tidak mengaktifkan app, di atas menu bar, ikut semua Space, tidak tampil di Mission Control.
final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 30), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Klik pertama langsung sampai ke tombol (panel tidak pernah menjadi key window).
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Memegang panel island: membuat, memposisikan di layar utama, mengikuti perubahan layar.
@MainActor
final class IslandController {
    let center: IslandCenter
    private var panel: IslandPanel?
    private var host: NSView?
    private var shrinkWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    init(timer: TimerStore, audit: AuditStore, timeline: TimelineStore?) {
        center = IslandCenter(timer: timer, audit: audit, timeline: timeline)
    }

    var isRunning: Bool { panel != nil }
    /// Hanya selftest: panel yang sedang tampil.
    var testPanel: NSPanel? { panel }

    func start() {
        guard panel == nil, let screen = NSScreen.screens.first else { return }
        center.setScreen(IslandScreen.of(screen))
        center.onLayout = { [weak self] in self?.place() }
        center.start()
        let p = IslandPanel()
        // Hosting view berukuran tetap (sebesar keadaan terbesar), disematkan ke tepi atas-tengah panel: mengubah
        // bingkai panel hanya memotong area yang tampil, isi tidak ditata ulang dan tidak melompat satu frame.
        let host = IslandHostingView(rootView: IslandView(center: center, timer: center.timer, audit: center.audit))
        host.sizingOptions = []
        host.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        root.autoresizesSubviews = true
        root.addSubview(host)
        p.contentView = root
        self.host = host
        panel = p
        place(force: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        if Motion.reduced { p.alphaValue = 1 } else {
            NSAnimationContext.runAnimationGroup { $0.duration = Motion.fadeIn; p.animator().alphaValue = 1 }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenChanged() }
        }
        DebugLog.write("island start notch=\(center.screen.notch.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-")")
    }

    func stop() {
        guard let p = panel else { return }
        panel = nil
        center.stop()
        center.onLayout = nil
        shrinkWork?.cancel()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        host = nil
        let close = { p.orderOut(nil); p.contentView = nil }
        if Motion.reduced { close() } else {
            NSAnimationContext.runAnimationGroup({ $0.duration = Motion.fadeOut; p.animator().alphaValue = 0 },
                                                 completionHandler: { MainActor.assumeIsolated { close() } })
        }
        DebugLog.write("island stop")
    }

    private func screenChanged() {
        guard let screen = NSScreen.screens.first else { return }
        center.setScreen(IslandScreen.of(screen))
        place(force: true)
    }

    /// Bingkai panel mengikuti pil. Membesar: panel langsung dibuat sebesar gabungan lama+baru sebelum morph mulai
    /// (pil beranimasi di dalamnya, tidak terpotong; ruang `shadowPad` menampung overshoot pegas). Mengecil: bingkai
    /// lama dipakai sampai pegas selesai, baru dikecilkan. Atas dan pusat panel tidak pernah bergeser, jadi pil tidak
    /// melompat saat bingkai berubah.
    private func place(force: Bool = false) {
        guard let p = panel else { return }
        let target = IslandGeometry.panelFrame(center.size, screen: center.screen)
        shrinkWork?.cancel()
        if force || Motion.reduced || !p.isVisible {
            p.setFrame(target, display: true)
            pinHost()
            return
        }
        let union = p.frame.union(target)
        if union != p.frame { p.setFrame(union, display: false) }
        guard union != target else { return }
        let w = DispatchWorkItem { [weak self, weak p] in
            guard let p, self?.panel === p else { return }
            p.setFrame(target, display: true)
        }
        shrinkWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + IslandRules.settle, execute: w)
    }

    /// Hosting view: ukuran tetap terbesar, atas rata dengan panel, berpusat. Selanjutnya autoresizing menjaganya.
    private func pinHost() {
        guard let p = panel, let host, let root = p.contentView else { return }
        let size = IslandGeometry.hostSize(center.screen)
        let b = root.bounds
        let f = NSRect(x: ((b.width - size.width) / 2).rounded(), y: b.height - size.height, width: size.width, height: size.height)
        if host.frame != f { host.frame = f }
    }
}
