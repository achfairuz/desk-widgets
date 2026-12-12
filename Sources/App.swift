import AppKit
import SwiftUI
import ServiceManagement
import UserNotifications
import Combine

enum AppPaths {
    /// Folder data: env DESKWIDGETS_HOME (uji / folder lain), default ~/Library/Application Support/DeskWidgets.
    static let support: URL = {
        let dir: URL
        if let h = ProcessInfo.processInfo.environment["DESKWIDGETS_HOME"], !h.isEmpty {
            dir = URL(fileURLWithPath: (h as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dir = base.appendingPathComponent("DeskWidgets", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
}

enum DebugLog {
    static var enabled = false
    static func write(_ msg: String) {
        guard enabled else { return }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
        let url = AppPaths.support.appendingPathComponent("debug.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Jendela borderless yang menempel di desktop tapi tetap bisa menjadi key window.
final class WidgetWindow: NSWindow {
    let widgetID: String
    /// Diisi ThemedRoot (WidgetMotion.swift): efek terangkat saat drag + animasi muncul/hilang.
    weak var motion: WidgetMotion?
    var fadeToken = 0
    init(id: String, size: NSSize) {
        widgetID = id
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        // Di atas ikon desktop/wallpaper, di bawah jendela aplikasi biasa.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// ⌘X/⌘C/⌘V/⌘A/⌘Z di kotak teks widget (app tanpa menu Edit, lihat EditKeys.swift).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || EditKeys.perform(event, in: self)
    }
}

struct WidgetSpec {
    let id: String
    let cardSize: NSSize
    /// Posisi default kartu: x dari kiri, y dari atas area layar yang terlihat (point).
    let defaultTopLeft: NSPoint
}

enum Layouts {
    static let ids = ["calendar", "timer", "timeline", "herdr", "notes", "audit", "emulator", "prompt",
                      "links", "kpi", "palette", "moodboard", "ideas", "devtools", "designtools", "channels"]

    // Pastel & Anime: Kalender + Timer di atas, Jadwal | herdr + Catatan di bawah (tidak berubah).
    static let classic: [WidgetSpec] = [
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 300, height: 320), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "timer", cardSize: NSSize(width: 280, height: 320), defaultTopLeft: NSPoint(x: 340, y: 18)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 300, height: 500), defaultTopLeft: NSPoint(x: 24, y: 354)),
        WidgetSpec(id: "herdr", cardSize: NSSize(width: 280, height: 84), defaultTopLeft: NSPoint(x: 340, y: 354)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 280, height: 400), defaultTopLeft: NSPoint(x: 340, y: 454)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 540, height: 600), defaultTopLeft: NSPoint(x: 640, y: 18)),
        // Emulator: kolom kanan, di sebelah Audit UI (640 + 540 + gutter 16).
        WidgetSpec(id: "emulator", cardSize: NSSize(width: 256, height: 620), defaultTopLeft: NSPoint(x: 1196, y: 18)),
        // Prompt Audit: tepat di bawah Audit UI (18 + 600 + gutter 14).
        WidgetSpec(id: "prompt", cardSize: NSSize(width: 540, height: 280), defaultTopLeft: NSPoint(x: 640, y: 632)),
    ]

    // Komik: halaman komik dengan gutter 14pt — baris 1 Timer (burst) | Kalender,
    // lalu strip lebar: tombol herdr, storyboard Jadwal, balon kata Catatan.
    static let comic: [WidgetSpec] = [
        WidgetSpec(id: "timer", cardSize: NSSize(width: 250, height: 300), defaultTopLeft: NSPoint(x: 24, y: 18)),
        WidgetSpec(id: "calendar", cardSize: NSSize(width: 330, height: 300), defaultTopLeft: NSPoint(x: 288, y: 18)),
        WidgetSpec(id: "herdr", cardSize: NSSize(width: 594, height: 66), defaultTopLeft: NSPoint(x: 24, y: 332)),
        WidgetSpec(id: "timeline", cardSize: NSSize(width: 594, height: 220), defaultTopLeft: NSPoint(x: 24, y: 412)),
        WidgetSpec(id: "notes", cardSize: NSSize(width: 594, height: 250), defaultTopLeft: NSPoint(x: 24, y: 646)),
        WidgetSpec(id: "audit", cardSize: NSSize(width: 600, height: 620), defaultTopLeft: NSPoint(x: 646, y: 18)),
        WidgetSpec(id: "emulator", cardSize: NSSize(width: 204, height: 505), defaultTopLeft: NSPoint(x: 1256, y: 18)),
        WidgetSpec(id: "prompt", cardSize: NSSize(width: 600, height: 262), defaultTopLeft: NSPoint(x: 646, y: 652)),
    ]

    /// Ukuran + posisi default widget di tema dan profil ini (tabel per profil di Profile.swift). Widget yang tidak
    /// ada di profil itu (mis. render uji) memakai spec dari profil lain.
    static func spec(_ id: String, _ kind: ThemeKind, _ profile: ProfileKind = AppConfig.shared.value.profile) -> WidgetSpec {
        if let s = table(kind, profile).first(where: { $0.id == id }) { return s }
        return ProfileKind.allCases.lazy.compactMap { table(kind, $0).first { $0.id == id } }.first!
    }

    /// Posisi tersimpan per profil dan per tema. Developer: Pastel & Anime berbagi kunci lama `pos.<id>`, Komik
    /// `pos.comic.<id>`; profil lain `pos.<profil>.<id>` / `pos.<profil>.comic.<id>`.
    static func posKey(_ id: String, _ kind: ThemeKind, _ profile: ProfileKind = .developer) -> String {
        let base = profile.isDeveloper ? "pos." : "pos.\(profile.rawValue)."
        return kind == .comic ? "\(base)comic.\(id)" : "\(base)\(id)"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var windows: [WidgetWindow] = []
    private var statusItem: NSStatusItem!
    private var hidden = false
    private let notes = NotesStore()
    private var timeline: TimelineStore!
    private let timer = TimerStore()
    private var herdr: HerdrStore?
    private let audit = AuditStore()
    private var emulator: EmulatorStore?
    private var links: LinksStore?
    private var kpi: KPIStore?
    private var ideas: IdeasStore?
    private var palettes: PaletteStore?
    private var moodboard: MoodboardStore?
    /// Widget alat per profil (ProfileTools.swift).
    private var devTools: DevToolsStore?
    private var designTools: DesignToolsStore?
    private var channels: ChannelsStore?
    private var configTimer: Timer?
    private var appliedWidgets: [String] = []
    /// Profil yang sedang diterapkan (nil = belum ada; lihat applyWidgetConfig).
    private var appliedProfile: ProfileKind?
    private var profile: ProfileKind { appliedProfile ?? AppConfig.shared.value.profile }
    private lazy var prompt = PromptStore()
    private var control: ControlWatcher!
    /// Dynamic Island (Island.swift); nil = mati (config `widgets.disabled` berisi "island").
    private var island: IslandController?
    private var themeSub: AnyCancellable?

    private var programmaticMove = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Satu instance saja.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "DeskWidgets")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty { NSApp.terminate(nil); return }

        let args = ProcessInfo.processInfo.arguments
        DebugLog.enabled = args.contains("--debug")
        UNUserNotificationCenter.current().delegate = self
        timeline = TimelineStore()
        control = ControlWatcher(timer: timer, eventStore: timeline.store)
        PMDialogWatcher.shared.openHerdr = { [weak self] in self?.openHerdr() }
        AgentAttentionWatcher.shared.openHerdr = { [weak self] in self?.openHerdr() }

        applyWidgetConfig()      // juga menyalakan/mematikan layanan PM/agent/PR sesuai profil (applyProfileServices)
        // config.json bisa diubah dari luar (deskctl config …): terapkan widget aktif / backend baru.
        configTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyWidgetConfig()
                self?.applyThemeConfig()
            }
        }
        setupStatusItem()
        enableLoginItemOnFirstRun()
        handleSIGTERM()
        RelayService.shared.start()      // diam kalau relay.appId kosong (RelayService.swift)
        VoiceCallService.shared.start()  // diam sampai HP memulai panggilan (VoiceBot.swift)

        if let i = args.firstIndex(of: "--debug-timer"), i + 1 < args.count, let secs = Double(args[i + 1]) {
            timer.set(seconds: secs)
            timer.start()
        }
        themeSub = ThemeManager.shared.$kind.dropFirst().receive(on: RunLoop.main).sink { [weak self] k in
            MainActor.assumeIsolated {
                for w in self?.windows ?? [] { w.appearance = NSAppearance(named: k == .anime ? .darkAqua : .aqua) }
                self?.applyLayout(k, animate: true)
                self?.rebuildMenu(theme: k)
            }
        }
        if let i = args.firstIndex(of: "--debug-theme"), i + 1 < args.count, let k = ThemeKind(rawValue: args[i + 1]) {
            ThemeManager.shared.apply(k, setWallpaper: true)
        }
        if args.contains("--debug-herdr-detect") {
            DebugLog.write("herdr detectClient=\(HerdrStore.detectClient())")
        }
        if args.contains("--debug-open-herdr") {
            openHerdr()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.clampWindowsOnScreen() }
        }
        DebugLog.write("launched windows=\(windows.count) login=\(SMAppService.mainApp.status.rawValue)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        notes.flush()
        emulator?.shutdown()
        RelayService.shared.stop()
        VoiceCallService.shared.stop()
    }

    /// SIGTERM (mis. `pkill` dari build.sh) → keluar normal supaya proses adb anak ikut dihentikan.
    private var sigterm: DispatchSourceSignal?
    private func handleSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { NSApp.terminate(nil) }
        src.resume()
        sigterm = src
    }

    // MARK: Windows

    private var currentKind: ThemeKind { ThemeManager.shared.kind }

    /// Ukuran jendela: kartu (ukuran tersimpan per profil + tema, lihat FlexLayout.swift) + bayangan.
    private func windowSize(_ spec: WidgetSpec, _ kind: ThemeKind) -> NSSize {
        let pad = Theme.shadowPad
        let card = Layouts.cardSize(spec, kind, profile)
        return NSSize(width: card.width + pad * 2, height: card.height + pad * 2)
    }

    private func makeWindow(_ id: String) {
        let spec = Layouts.spec(id, currentKind, profile)
        let size = windowSize(spec, currentKind)
        let w = WidgetWindow(id: id, size: size)
        let root: AnyView
        switch id {
        case "calendar": root = AnyView(CalendarWidget(audit: audit))
        case "timer": root = AnyView(TimerWidget(store: timer))
        case "timeline": root = AnyView(TimelineWidget(store: timeline, audit: audit))
        case "herdr":
            if herdr == nil { herdr = HerdrStore() }
            root = AnyView(HerdrWidget(store: herdr!))
        case "audit": root = AnyView(AuditWidget(store: audit))
        case "emulator":
            if emulator == nil { emulator = EmulatorStore() }
            root = AnyView(EmulatorWidget(store: emulator!))
        case "prompt": root = AnyView(PromptWidget(store: prompt, audit: audit))
        case "links":
            if links == nil { links = LinksStore() }
            root = AnyView(LinksWidget(store: links!))
        case "kpi":
            if kpi == nil { kpi = KPIStore() }
            root = AnyView(KPIWidget(store: kpi!))
        case "palette":
            if palettes == nil { palettes = PaletteStore() }
            root = AnyView(PaletteWidget(store: palettes!))
        case "ideas":
            if ideas == nil { ideas = IdeasStore() }
            root = AnyView(IdeasWidget(store: ideas!))
        case "moodboard":
            if moodboard == nil { moodboard = MoodboardStore() }
            root = AnyView(MoodboardWidget(store: moodboard!))
        case "devtools":
            if devTools == nil { devTools = DevToolsStore() }
            root = AnyView(DevToolsWidget(store: devTools!))
        case "designtools":
            if designTools == nil { designTools = DesignToolsStore() }
            if palettes == nil { palettes = PaletteStore() }
            root = AnyView(DesignToolsWidget(store: designTools!, palettes: palettes!))
        case "channels":
            if channels == nil { channels = ChannelsStore() }
            root = AnyView(ChannelsWidget(store: channels!))
        default: root = AnyView(NotesWidget(store: notes))
        }
        let host = NSHostingView(rootView: ThemedRoot(content: ProfiledRoot(content: ResizableCard(content: root.frame(maxWidth: .infinity, maxHeight: .infinity)))))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        w.contentView = host
        w.appearance = NSAppearance(named: currentKind == .anime ? .darkAqua : .aqua)
        w.setFrameOrigin(savedOrigin(spec, currentKind) ?? defaultOrigin(spec, currentKind))
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, !self.programmaticMove, let win = n.object as? WidgetWindow else { return }
                let o = win.frame.origin
                UserDefaults.standard.set([o.x, o.y], forKey: Layouts.posKey(win.widgetID, self.currentKind, self.profile))
            }
        }
        if !hidden { w.fadeIn() }
        windows.append(w)
    }

    /// Pindahkan/ubah ukuran semua jendela ke layout tema `kind` di profil aktif (posisi tersimpan per profil + tema).
    private func applyLayout(_ kind: ThemeKind, animate: Bool) {
        programmaticMove = true
        defer { programmaticMove = false }
        for w in windows {
            let spec = Layouts.spec(w.widgetID, kind, profile)
            let origin = savedOrigin(spec, kind) ?? defaultOrigin(spec, kind)
            let frame = NSRect(origin: origin, size: windowSize(spec, kind))
            if w.frame != frame { w.setFrame(frame, display: true, animate: animate && !hidden) }
        }
        DebugLog.write("layout=\(kind.rawValue)")
    }

    private func defaultOrigin(_ spec: WidgetSpec, _ kind: ThemeKind) -> NSPoint {
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let pad = Theme.shadowPad
        let x = vf.minX + spec.defaultTopLeft.x - pad
        let topY = vf.maxY - spec.defaultTopLeft.y + pad
        return NSPoint(x: x, y: topY - windowSize(spec, kind).height)
    }

    private func savedOrigin(_ spec: WidgetSpec, _ kind: ThemeKind) -> NSPoint? {
        guard let a = UserDefaults.standard.array(forKey: Layouts.posKey(spec.id, kind, profile)) as? [Double], a.count == 2 else { return nil }
        let p = NSPoint(x: a[0], y: a[1])
        let rect = NSRect(origin: p, size: NSSize(width: 60, height: 60)).offsetBy(dx: 40, dy: 40)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(rect) } ? p : nil
    }

    private func clampWindowsOnScreen() {
        programmaticMove = true
        defer { programmaticMove = false }
        for w in windows where !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(w.frame) }) {
            w.setFrameOrigin(defaultOrigin(Layouts.spec(w.widgetID, currentKind, profile), currentKind))
        }
    }

    /// Reset posisi (dan ukuran kartu) memakai default tema dan profil yang sedang aktif.
    @objc private func resetPositions() {
        for w in windows {
            UserDefaults.standard.removeObject(forKey: Layouts.posKey(w.widgetID, currentKind, profile))
            UserDefaults.standard.removeObject(forKey: Layouts.sizeKey(w.widgetID, currentKind, profile))
        }
        applyLayout(currentKind, animate: true)
    }

    /// "Kunci posisi": widget tidak bisa digeser (Reset posisi tetap bekerja).
    @objc private func toggleLock() {
        WidgetLock.isOn.toggle()
        rebuildMenu()
    }

    @objc private func toggleHidden() {
        hidden.toggle()
        for w in windows { hidden ? w.fadeOut() : w.fadeIn() }
        rebuildMenu()
    }

    /// Widget aktif menurut config.json `widgets.enabled` (herdr hanya bila backend = herdr).
    private func isWidgetOff(_ windowID: String) -> Bool { !AppConfig.shared.value.isEnabled(WidgetID.configID(windowID)) }

    /// Buat jendela untuk widget yang baru diaktifkan, tutup (dan hentikan polling) yang dimatikan. Profil baru
    /// (config.json `profile.name`): set widget, layout dan layanan PM/agent/PR ikut berganti.
    private func applyWidgetConfig() {
        let cfg = AppConfig.shared.value
        applyIsland(cfg)
        let enabled = cfg.profile.available.filter(cfg.isEnabled)
        let profileChanged = cfg.profile != appliedProfile
        guard enabled != appliedWidgets || profileChanged else { return }
        appliedWidgets = enabled
        var relayout = false
        if profileChanged {
            let first = appliedProfile == nil
            appliedProfile = cfg.profile
            ProfileState.shared.kind = cfg.profile
            applyProfileServices(cfg.profile)
            if !first { AuditDetail.shared.close() }
            relayout = !first
            DebugLog.write("profil: \(cfg.profile.rawValue)")
        }
        for id in Layouts.ids {
            let on = cfg.isEnabled(WidgetID.configID(id))
            let existing = windows.first { $0.widgetID == id }
            if on, existing == nil {
                makeWindow(id)
            } else if !on, let w = existing {
                w.fadeOut { w.contentView = nil }
                windows.removeAll { $0 === w }
                if id == "emulator" { emulator?.stop(); emulator = nil }
                if id == "herdr" { herdr?.stop(); herdr = nil }
                if id == "links" { links?.stop(); links = nil }
                if id == "kpi" { kpi?.stop(); kpi = nil }
                if id == "ideas" { ideas?.stop(); ideas = nil }
                if id == "palette" { palettes?.stop(); palettes = nil }
                if id == "moodboard" { moodboard?.stop(); moodboard = nil }
                if id == "devtools" { devTools?.stop(); devTools = nil }
                if id == "designtools" { designTools?.stop(); designTools = nil }
                if id == "channels" { channels?.stop(); channels = nil }
            }
        }
        if relayout { applyLayout(currentKind, animate: true) }   // jendela yang tetap ada pindah ke layout profil baru
        if cfg.isEnabled("pmDialog") { PMDialogWatcher.shared.start() } else { PMDialogWatcher.shared.stop() }
        DebugLog.write("widgets aktif: \(enabled)")
        rebuildMenu()
    }

    /// Dynamic Island: default nyala di semua profil, dimatikan lewat menu / `deskctl config disable-widget island`.
    private func applyIsland(_ cfg: ConfigValue) {
        let on = cfg.isEnabled("island")
        guard on != (island?.isRunning ?? false) else { return }
        if on {
            if island == nil { island = IslandController(timer: timer, audit: audit, timeline: timeline) }
            island?.start()
        } else {
            island?.stop()
        }
        rebuildMenu()
    }

    @objc private func toggleIsland() {
        AppConfig.shared.setWidget("island", enabled: !AppConfig.shared.value.isEnabled("island"))
        applyIsland(AppConfig.shared.value)
    }

    /// Layanan yang hanya ada di profil developer: store Prompt, popup pesan PM, pemindai agent, cek konflik PR.
    /// Di profil lain semuanya dihentikan (tidak ada polling herdr / gh / pm-messages.json). Popup izin PM diatur
    /// applyWidgetConfig lewat widget `pmDialog`, yang tidak tersedia di luar developer.
    private func applyProfileServices(_ p: ProfileKind) {
        if p.isDeveloper {
            AuditDetail.shared.configure(audit: audit, prompt: prompt)
            PMDialogWatcher.shared.prompt = prompt
            PMMessagePopup.prompt = prompt
            AgentAttentionWatcher.shared.start()
            PRConflictWatcher.shared.start()
            PMMessageStore.shared.start()
        } else {
            AuditDetail.shared.configure(audit: audit, prompt: nil)
            AgentAttentionWatcher.shared.stop()
            PRConflictWatcher.shared.stop()
            PMMessageStore.shared.stop()
        }
    }

    /// theme.name di config.json diubah dari luar (web UI / deskctl): ikuti tanpa mengganti wallpaper.
    /// auto/light/dark (khusus web) diabaikan.
    private var appliedConfigTheme: String? = AppConfig.shared.value.themeName
    private func applyThemeConfig() {
        let name = AppConfig.shared.value.themeName
        guard name != appliedConfigTheme else { return }
        appliedConfigTheme = name
        if let k = ThemeKind(rawValue: name ?? ""), k != ThemeManager.shared.kind {
            ThemeManager.shared.apply(k, setWallpaper: false)
        }
    }

    private func openHerdr() {
        if herdr == nil { herdr = HerdrStore() }
        herdr?.open()
    }

    @objc private func toggleWidgetItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        AppConfig.shared.setWidget(id, enabled: !AppConfig.shared.value.isEnabled(id))
        applyWidgetConfig()
    }

    /// Buka config.json di editor teks; dibuat dulu kalau belum ada.
    @objc private func openRepoConfig() {
        RepoConfig.reload()
        let url = RepoConfig.url
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if FileManager.default.fileExists(atPath: textEdit.path) {
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "cloud.fill", accessibilityDescription: "Desk Widgets")
            b.image?.isTemplate = true
        }
        rebuildMenu()
    }

    @objc private func chooseProfile(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = ProfileKind(rawValue: raw) else { return }
        AppConfig.shared.setProfile(k)
        applyWidgetConfig()
    }

    @objc private func chooseTheme(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let k = ThemeKind(rawValue: raw) else { return }
        ThemeManager.shared.apply(k, setWallpaper: true)
    }

    private func rebuildMenu(theme: ThemeKind? = nil) {
        guard statusItem != nil else { return }      // dipanggil sebelum setupStatusItem() saat start
        let current = theme ?? ThemeManager.shared.kind
        let m = NSMenu()
        let title = NSMenuItem(title: "Desk Widgets ✦", action: nil, keyEquivalent: "")
        title.isEnabled = false
        m.addItem(title)
        m.addItem(.separator())
        m.addItem(item("Reset posisi & ukuran", #selector(resetPositions)))
        let lock = item("Kunci posisi", #selector(toggleLock))
        lock.state = WidgetLock.isOn ? .on : .off
        m.addItem(lock)
        m.addItem(item("Pengaturan (config.json)…", #selector(openRepoConfig)))
        m.addItem(MCPMenu.shared.menuItem())      // MCPHub.swift
        m.addItem(item(hidden ? "Tampilkan widget" : "Sembunyikan widget", #selector(toggleHidden)))
        let widgetsItem = NSMenuItem(title: "Widget", action: nil, keyEquivalent: "")
        let wsub = NSMenu()
        let cfg = AppConfig.shared.value
        for id in cfg.profile.available {
            let wi = item(WidgetID.title(id, cfg.profile), #selector(toggleWidgetItem(_:)))
            wi.representedObject = id
            wi.state = cfg.isEnabled(id) ? .on : .off
            if id == "herdr" && cfg.backend != .herdr {
                wi.isEnabled = false
                wi.title += " (backend \(cfg.backend.rawValue))"
                wi.action = nil
            }
            wsub.addItem(wi)
        }
        widgetsItem.submenu = wsub
        m.addItem(widgetsItem)
        let islandItem = item("Dynamic Island", #selector(toggleIsland))
        islandItem.state = cfg.isEnabled("island") ? .on : .off
        m.addItem(islandItem)
        let profileItem = NSMenuItem(title: "Profil", action: nil, keyEquivalent: "")
        let psub = NSMenu()
        for k in ProfileKind.allCases {
            let pi = item(k.menuTitle, #selector(chooseProfile(_:)))
            pi.representedObject = k.rawValue
            pi.state = k == cfg.profile ? .on : .off
            psub.addItem(pi)
        }
        profileItem.submenu = psub
        m.addItem(profileItem)
        let themeItem = NSMenuItem(title: "Tema", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for k in ThemeKind.allCases {
            let ti = item(k.menuTitle, #selector(chooseTheme(_:)))
            ti.representedObject = k.rawValue
            ti.state = k == current ? .on : .off
            sub.addItem(ti)
        }
        themeItem.submenu = sub
        m.addItem(themeItem)
        m.addItem(item("Sambungkan HP…", #selector(showMobilePair)))
        let login = item("Buka saat login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        m.addItem(.separator())
        m.addItem(item("Keluar", #selector(quit), key: "q"))
        statusItem.menu = m
    }

    private func item(_ t: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    /// QR + kode 6 digit untuk app DeskWidgets Mobile (MobilePair.swift).
    @objc private func showMobilePair() { MobilePairWindow.show() }

    @objc private func quit() { NSApp.terminate(nil) }   // notes.flush() + emulator?.shutdown() di applicationWillTerminate

    // MARK: Login item

    private func enableLoginItemOnFirstRun() {
        let key = "loginItemConfigured"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
        rebuildMenu()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let a = NSAlert()
            a.messageText = "Tidak bisa mengubah 'Buka saat login'"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        rebuildMenu()
    }

    // MARK: Notifications

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    /// Klik notifikasi "Balasan PM" → tampilkan widget Prompt Audit dan buka balasannya.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let id = info["promptReply"] as? String
        let focus = info["focusReply"] as? Bool ?? false
        let pmMsg = info["pmMessage"] as? String
        let agentAlert = info["agentAlert"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if agentAlert != nil { AgentAttentionWatcher.shared.showFromNotification() }
                if let pmMsg { PMMessagePopup.showFromNotification(pmMsg) }
                if let id { PromptReplyPopup.showFromNotification(id, focusReply: focus) }
            }
        }
        completionHandler()
    }
}
