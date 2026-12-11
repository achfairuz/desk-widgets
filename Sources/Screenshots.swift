import SwiftUI
import AppKit

// MARK: - `DeskWidgets --render-screenshots <folder>`
//
// Render widget Audit, Timer, Catatan dan Prompt untuk setiap tema ke <folder>/macos-<tema>.png lalu keluar.
// `--profile <developer|marketing|design|all>` (default: profil di config.json): profil lain dirender ke
// <folder>/macos-<profil>-<tema>.png dengan widget profil itu (Marketing: Tugas manual, Target/KPI, Tautan Cepat;
// Desain: Tugas manual, Palet Warna, Moodboard), dari links.json / kpi.json / palette.json / moodboard.dir. Rencana
// Ide (ideas.json) ikut di setiap profil.
// `--detail <id>` (boleh berulang): popup detail tugas itu juga, ke <folder>/macos-<tema>-detail-<id>.png.
// `--agents`: panel "Agent butuh kamu" dari agent-attention.json di folder data, ke <folder>/macos-<tema>-agents.png.
// Dynamic Island selalu ikut: tiga keadaan (kompak, melebar, besar) dengan dan tanpa notch, ke
// <folder>/macos-<tema>-island.png (profil lain: macos-<profil>-<tema>-island.png).
// Jendela offscreen yang tidak pernah ditampilkan (tidak di-orderFront, policy .prohibited); ImageRenderer tidak
// dipakai karena tidak menggambar NSViewRepresentable / List. Pakai bersama DESKWIDGETS_HOME=<folder data contoh>: semua data dibaca dari
// sana. Tidak menulis config.json, tidak mengubah tema/UserDefaults, tidak memakai wallpaper (latar = gradien).
// Widget Kalender/Jadwal tidak ikut karena membaca Kalender macOS (izin).
// Widget alat profil ikut di halamannya: Alat Dev (PR dari cache dev-prs.json, tanpa gh), Alat Desain (app terpasang +
// file terbaru lewat Spotlight di folder rumah, tautan dari design-tools.json), Kanal Marketing (content-plan.json).
// `--pm-dialogs`: popup PM dari event hook (permission_prompt pane lain) ke <folder>/macos-<tema>-pmdialog-<nama>.png:
// `before` (popup generik lama "Ya, izinkan"), `question` (layar AskUserQuestion pane asal terbaca), `permission`
// (layar "Do you want to proceed?"), `fallback` (layar tidak terbaca: netral, "Buka terminal").
// `--sizes`: juga lembar ukuran per profil + tema ke <folder>/macos-<profil>-<tema>-sizes.png: Tugas di lebar 360,
// 460 dan 600, lalu setiap widget profil itu (kecuali Jadwal / herdr / emulator / Prompt) sempit dan lebar.
enum ScreenshotRenderer {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-screenshots") else { return }
        guard i + 1 < args.count else {
            FileHandle.standardError.write(Data("pakai: DeskWidgets --render-screenshots <folder>\n".utf8))
            exit(2)
        }
        AppConfig.shared.readOnly = true
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let details = args.indices.filter { args[$0] == "--detail" && $0 + 1 < args.count }.map { args[$0 + 1] }
        var profiles = [AppConfig.shared.value.profile]
        if let j = args.firstIndex(of: "--profile"), j + 1 < args.count {
            if args[j + 1] == "all" {
                profiles = ProfileKind.allCases
            } else if let k = ProfileKind(rawValue: args[j + 1]) {
                profiles = [k]
            } else {
                FileHandle.standardError.write(Data("profil tidak dikenal: \(args[j + 1]) (developer, marketing, design, all)\n".utf8))
                exit(2)
            }
        }
        let code = MainActor.assumeIsolated {
            render(to: dir, details: details, agents: args.contains("--agents"), profiles: profiles, sizes: args.contains("--sizes"),
                   pmDialogs: args.contains("--pm-dialogs"))
        }
        exit(code)
    }

    @MainActor
    static func render(to dir: URL, details: [String] = [], agents: Bool = false,
                       profiles: [ProfileKind] = [.developer], sizes: Bool = false, pmDialogs: Bool = false) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let audit = AuditStore()
        let timer = TimerStore()
        let notes = NotesStore()
        let prompt = PromptStore()
        let designTools = DesignToolsStore(watch: false, live: false)
        designTools.loadRecentNow()
        let extra = ScreenshotPage.Extra(links: LinksStore(watch: false), kpi: KPIStore(watch: false), ideas: IdeasStore(watch: false),
                                         palettes: PaletteStore(watch: false), moodboard: MoodboardStore(watch: false),
                                         devTools: DevToolsStore(watch: false, live: false), designTools: designTools,
                                         channels: ChannelsStore(watch: false))
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failed = false
        var jobs: [(ThemeKind, String, AnyView)] = []
        if agents { AgentAttentionWatcher.shared.preview(AgentAttention.readState().alerts) }
        PMMessageStore.shared.reload(notify: false)   // kabar PM terakhir (island)
        PRConflictWatcher.shared.preview()   // badge "Konflik" dari pr-conflicts.json di folder data (tanpa cek gh)
        let islandTimer = TimerStore()
        islandTimer.totalSeconds = 25 * 60
        islandTimer.remaining = 17 * 60 + 42
        islandTimer.running = true                  // hanya tampilan: tanpa ticker
        for profile in profiles {
            for kind in ThemeKind.allCases {
                let name = profile.isDeveloper ? "macos-\(kind.rawValue)-island.png" : "macos-\(profile.rawValue)-\(kind.rawValue)-island.png"
                jobs.append((kind, name, AnyView(IslandShowcase(kind: kind, profile: profile, timer: islandTimer, audit: audit))))
            }
        }
        for profile in profiles where sizes {
            for kind in ThemeKind.allCases {
                jobs.append((kind, "macos-\(profile.rawValue)-\(kind.rawValue)-sizes.png",
                             AnyView(SizeSheet(kind: kind, profile: profile, audit: audit, timer: timer, notes: notes, extra: extra)
                                .environment(\.palette, kind.palette).environment(\.profile, profile))))
            }
        }
        for profile in profiles where !profile.isDeveloper {
            for kind in ThemeKind.allCases {
                jobs.append((kind, "macos-\(profile.rawValue)-\(kind.rawValue).png",
                             AnyView(ScreenshotPage(kind: kind, audit: audit, timer: timer, notes: notes, prompt: prompt,
                                                    profile: profile, extra: extra)
                                .environment(\.palette, kind.palette).environment(\.profile, profile))))
                for id in details {
                    jobs.append((kind, "macos-\(profile.rawValue)-\(kind.rawValue)-detail-\(id).png",
                                 AnyView(AuditDetailCard(audit: audit, id: id, promptAvailable: false)
                                    .padding(20).background(ScreenshotPage.backdrop(kind))
                                    .environment(\.palette, kind.palette).environment(\.profile, profile))))
                }
            }
        }
        for kind in ThemeKind.allCases where profiles.contains(.developer) {
            if agents {
                jobs.append((kind, "macos-\(kind.rawValue)-agents.png",
                             AnyView(AgentAttentionCard().padding(20).background(ScreenshotPage.backdrop(kind))
                                .environment(\.palette, kind.palette))))
            }
            jobs.append((kind, "macos-\(kind.rawValue).png",
                         AnyView(ScreenshotPage(kind: kind, audit: audit, timer: timer, notes: notes, prompt: prompt, extra: extra)
                            .environment(\.palette, kind.palette))))
            for id in details {
                jobs.append((kind, "macos-\(kind.rawValue)-detail-\(id).png",
                             AnyView(AuditDetailCard(audit: audit, id: id, promptAvailable: true)
                                .padding(20).background(ScreenshotPage.backdrop(kind))
                                .environment(\.palette, kind.palette))))
            }
        }
        var pmJobs: [(ThemeKind, String, AnyView, PMDialog)] = []
        if pmDialogs {
            for kind in ThemeKind.allCases {
                for (n, d) in pmDialogSamples() {
                    pmJobs.append((kind, "macos-\(kind.rawValue)-pmdialog-\(n).png",
                                   AnyView(PMDialogCard().padding(20).background(ScreenshotPage.backdrop(kind))
                                      .environment(\.palette, kind.palette)), d))
                }
            }
        }
        for (kind, name, page, d) in pmJobs {
            PMDialogWatcher.shared.preview(d)          // PMDialogCard membaca popup dari watcher bersama
            failed = !renderJob(kind, name, page, dir) || failed
        }
        if pmDialogs { PMDialogWatcher.shared.preview(nil) }
        for (kind, name, page) in jobs {
            failed = !renderJob(kind, name, page, dir) || failed
        }
        return failed ? 1 : 0
    }

    /// Contoh popup PM dari event hook sesi lain (tab "bug-2"), sebelum dan sesudah layar pane asal dibaca.
    @MainActor
    static func pmDialogSamples() -> [(String, PMDialog)] {
        let origin = PaneOrigin(pane: "w1:p40", backend: .herdr, tab: "bug-2")
        // Popup generik lama: satu tombol "Ya, izinkan" yang mengirim Enter (diam-diam memilih opsi 1).
        let before = PMDialog(kind: .permission, tabs: [], title: "pm", body: [], question: "Claude needs your permission",
                              options: [.init(number: 1, label: "Ya, izinkan", detail: "Enter — pilihan pertama di terminal", isOther: false)],
                              cursor: 1, multiSelect: false, source: .hook, hookID: "x", origin: origin)
        let ev: [String: Any] = ["id": "x", "at": ISO8601DateFormatter().string(from: Date()), "type": "permission_prompt",
                                 "message": "Claude needs your permission", "cwd": "/Users/me/pm", "pane": origin.pane, "tab": "bug-2"]
        guard let g = PMDialogWatcher.dialog(fromHook: ev, canSendKeys: true) else { return [("before", before)] }
        var out = [("before", before)]
        if let q = PMDialogWatcher.resolveHook(g, screen: SelfTest.askScreen) { out.append(("question", q)) }
        if let p = PMDialogWatcher.resolveHook(g, screen: SelfTest.permScreen) { out.append(("permission", p)) }
        out.append(("fallback", g))
        return out
    }

    @MainActor
    private static func renderJob(_ kind: ThemeKind, _ name: String, _ page: AnyView, _ dir: URL) -> Bool {
        do {   // satu halaman offscreen -> PNG
            let host = NSHostingView(rootView: page)
            let size = host.fittingSize
            let win = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                               styleMask: .borderless, backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: kind == .anime ? .darkAqua : .aqua)
            win.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))   // biarkan SwiftUI/List selesai menggambar
            let out = dir.appendingPathComponent(name)
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                print("GAGAL: \(out.lastPathComponent)")
                return false
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            win.close()
            guard let png = rep.representation(using: .png, properties: [:]) else {
                print("GAGAL: \(out.lastPathComponent)")
                return false
            }
            do {
                try png.write(to: out)
                print("\(out.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
                return true
            } catch {
                print("GAGAL: \(out.path): \(error)")
                return false
            }
        }
    }
}

/// Susunan widget seperti di desktop (ukuran dari Layouts), di atas latar gradien per tema.
struct ScreenshotPage: View {
    let kind: ThemeKind
    let audit: AuditStore
    let timer: TimerStore
    let notes: NotesStore
    let prompt: PromptStore
    var profile: ProfileKind = .developer
    var extra: Extra? = nil

    /// Store widget profil Marketing / Desain.
    struct Extra {
        let links: LinksStore
        let kpi: KPIStore
        let ideas: IdeasStore
        let palettes: PaletteStore
        let moodboard: MoodboardStore
        let devTools: DevToolsStore
        let designTools: DesignToolsStore
        let channels: ChannelsStore
    }

    private func sized<V: View>(_ id: String, _ v: V) -> some View {
        let s = Layouts.spec(id, kind, profile).cardSize
        return v.frame(width: s.width + Theme.shadowPad * 2, height: s.height + Theme.shadowPad * 2)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            VStack(spacing: 2) {
                sized("timer", TimerWidget(store: timer))
                sized("notes", NotesWidget(store: notes))
            }
            switch (profile, extra) {
            case (.marketing, let e?):
                VStack(spacing: 2) {
                    sized("audit", AuditWidget(store: audit))
                    sized("kpi", KPIWidget(store: e.kpi))
                }
                VStack(spacing: 2) {
                    sized("channels", ChannelsWidget(store: e.channels))
                    sized("links", LinksWidget(store: e.links))
                }
                sized("ideas", IdeasWidget(store: e.ideas))
            case (.design, let e?):
                VStack(spacing: 2) {
                    sized("audit", AuditWidget(store: audit))
                    sized("palette", PaletteWidget(store: e.palettes))
                }
                VStack(spacing: 2) {
                    sized("designtools", DesignToolsWidget(store: e.designTools, palettes: e.palettes))
                    sized("moodboard", MoodboardWidget(store: e.moodboard))
                }
                sized("ideas", IdeasWidget(store: e.ideas))
            default:
                VStack(spacing: 2) {
                    sized("audit", AuditWidget(store: audit))
                    sized("prompt", PromptWidget(store: prompt, audit: audit))
                }
                if let e = extra {
                    VStack(spacing: 2) {
                        sized("devtools", DevToolsWidget(store: e.devTools))
                        sized("ideas", IdeasWidget(store: e.ideas))
                    }
                }
            }
        }
        .padding(20)
        .background(Self.backdrop(kind))
    }

    @ViewBuilder static func backdrop(_ kind: ThemeKind) -> some View {
        switch kind {
        case .pastel:
            LinearGradient(colors: [Theme.cream, Theme.lavenderSoft, Theme.pinkSoft], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .anime:
            LinearGradient(colors: [Color(hex: 0x17122E), Color(hex: 0x4A2C86), Color(hex: 0xB9508F)], startPoint: .top, endPoint: .bottom)
        case .comic:
            ZStack {
                Comic.yellow
                Halftone(color: Comic.ink, opacity: 0.12, spacing: 10)
            }
        }
    }
}

// MARK: - Dynamic Island (render)

/// Tiga keadaan island untuk satu tema: kiri layar dengan notch, kanan tanpa notch (di bawah menu bar).
/// Isi dari folder data (tugas berjalan, kabar PM, agent, konflik); kejadian "melebar" dibuat dari data itu.
@MainActor
struct IslandShowcase: View {
    let kind: ThemeKind
    let profile: ProfileKind
    let timer: TimerStore
    let audit: AuditStore

    static let notchScreen = IslandScreen(frame: NSRect(x: 0, y: 0, width: 1512, height: 982), menuBarHeight: 32,
                                          notch: NSSize(width: 185, height: 32), notchMidX: 756)
    static let plainScreen = IslandScreen(frame: NSRect(x: 0, y: 0, width: 1920, height: 1080), menuBarHeight: 24)
    static let canvas: CGFloat = 540

    struct Row: Identifiable {
        let mode: IslandMode
        let notch: IslandCenter
        let plain: IslandCenter
        var id: String { mode.rawValue }
    }

    var rows: [Row] {
        let sticky = profile.isDeveloper
            ? IslandRules.stickyEvents(dialog: nil, agents: AgentAttentionWatcher.shared.alerts, profile: profile) : []
        let conflicts = profile.isDeveloper ? IslandRules.conflictAlerts(audit.items, PRConflictWatcher.shared.conflicts) : []
        let next = profile.isDeveloper ? nil : IslandUpcoming(id: "demo", title: "Rapat kampanye", start: Date().addingTimeInterval(25 * 60))
        let event: IslandEvent
        if let m = profile.isDeveloper ? PMMessageStore.shared.messages.first : nil {
            event = IslandRules.messageEvents(known: [], messages: [m])[0]
        } else if let it = audit.items.first(where: { $0.status == "review" }) ?? audit.items.first {
            event = IslandEvent(id: "demo", kind: .taskStatus, title: "#\(it.id) \(it.task)", detail: "Berjalan → \(StatusColor.label(it.status))")
        } else {
            event = IslandRules.timerEvent(wasFinished: false, finished: true, label: nil, total: 1500, now: Date())!
        }
        var out: [Row] = []
        for m in IslandMode.allCases {
            // Agent yang menunggu selalu melebarkan pil; di render hanya dipakai untuk daftar kartu besar, supaya
            // baris kompak dan melebar (kejadian biasa) tetap terlihat.
            let st = m == .large ? sticky : []
            out.append(Row(mode: m, notch: make(m, event, st, conflicts, next, Self.notchScreen),
                           plain: make(m, event, st, conflicts, next, Self.plainScreen)))
        }
        return out
    }

    private func make(_ m: IslandMode, _ e: IslandEvent, _ sticky: [IslandEvent], _ conflicts: [IslandEvent],
                      _ next: IslandUpcoming?, _ sc: IslandScreen) -> IslandCenter {
        let c = IslandCenter(timer: timer, audit: audit, timeline: nil, profile: profile)
        c.preview(mode: m, transient: e, sticky: sticky, conflicts: conflicts, next: next, screen: sc)
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dynamic Island · \(kind.menuTitle) · \(profile.title)").font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(kind == .anime ? .white : Theme.ink)
            ForEach(rows) { r in
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.mode.title.capitalized + (r.mode == .large ? " (hover / klik)" : r.mode == .expanded ? " (kejadian baru)" : " (diam)"))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(kind == .anime ? .white.opacity(0.8) : Theme.inkSoft)
                    HStack(alignment: .top, spacing: 16) {
                        screenTop(r.notch, notch: true)
                        screenTop(r.plain, notch: false)
                    }
                }
            }
        }
        .padding(20)
        .background(ScreenshotPage.backdrop(kind))
    }

    /// Potongan atas layar: menu bar tembus pandang + island. Dengan notch: notch fisik digambar hitam di bawah pil
    /// (pil menutupinya persis, seperti di layar sungguhan).
    private func screenTop(_ c: IslandCenter, notch: Bool) -> some View {
        let sc = notch ? Self.notchScreen : Self.plainScreen
        let top = notch ? 0 : sc.menuBarHeight + IslandGeometry.gap
        return ZStack(alignment: .top) {
            Rectangle().fill(Color.white.opacity(kind == .anime ? 0.12 : 0.45)).frame(height: sc.menuBarHeight)
                .overlay(alignment: .leading) {
                    Text("  Desk Widgets   File   Edit").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(kind == .anime ? .white.opacity(0.7) : .black.opacity(0.6))
                }
            if let n = sc.notch {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous)
                    .fill(Color.black).frame(width: n.width, height: n.height)
            }
            IslandView(center: c, timer: timer, audit: audit, kindOverride: kind)
                .environment(\.islandStill, true)
                .padding(.top, top)
        }
        .frame(width: Self.canvas, height: c.size.height + top + 22, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Text(notch ? "dengan notch" : "tanpa notch").font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(kind == .anime ? .white.opacity(0.6) : Theme.inkSoft).padding(6)
        }
    }
}

// MARK: - Lembar ukuran (`--sizes`)

/// Widget Tugas di beberapa lebar, lalu setiap widget profil sempit dan lebar, untuk memeriksa tata letak fleksibel.
struct SizeSheet: View {
    let kind: ThemeKind
    let profile: ProfileKind
    let audit: AuditStore
    let timer: TimerStore
    let notes: NotesStore
    let extra: ScreenshotPage.Extra

    static let auditWidths: [CGFloat] = [360, 460, 600]

    private func card<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(kind == .anime ? .white.opacity(0.85) : Theme.inkSoft).padding(.leading, Theme.shadowPad)
            v.frame(width: w + Theme.shadowPad * 2, height: h + Theme.shadowPad * 2)
        }
    }

    @ViewBuilder private func widget(_ id: String) -> some View {
        switch id {
        case "calendar": CalendarWidget(audit: audit)
        case "timer": TimerWidget(store: timer)
        case "notes": NotesWidget(store: notes)
        case "links": LinksWidget(store: extra.links)
        case "kpi": KPIWidget(store: extra.kpi)
        case "ideas": IdeasWidget(store: extra.ideas)
        case "palette": PaletteWidget(store: extra.palettes)
        case "moodboard": MoodboardWidget(store: extra.moodboard)
        case "devtools": DevToolsWidget(store: extra.devTools)
        case "designtools": DesignToolsWidget(store: extra.designTools, palettes: extra.palettes)
        case "channels": ChannelsWidget(store: extra.channels)
        default: EmptyView()
        }
    }

    /// Widget yang dicek: semua di profil ini kecuali Tugas (baris sendiri) dan yang butuh izin / proses luar.
    var others: [String] {
        profile.available.map(WidgetID.windowID).filter { !["audit", "timeline", "prompt", "pmDialog", "herdr", "emulator"].contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ukuran fleksibel · \(kind.menuTitle) · \(profile.title)").font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(kind == .anime ? .white : Theme.ink)
            HStack(alignment: .top, spacing: 2) {
                ForEach(Self.auditWidths, id: \.self) { w in card(AuditWidget(store: audit), w, 560, "Tugas \(Int(w))") }
            }
            // Setiap widget: minimum (220 × tinggi bawaan) dan lebar (1,6 × bawaan).
            ForEach(Array(stride(from: 0, to: others.count, by: 3)), id: \.self) { i in
                HStack(alignment: .top, spacing: 2) {
                    ForEach(others[i..<min(i + 3, others.count)], id: \.self) { id in
                        let d = Layouts.spec(id, kind, profile).cardSize
                        card(widget(id), Layouts.minCard.width, max(d.height, 220), "\(WidgetID.title(id, profile)) \(Int(Layouts.minCard.width))")
                        card(widget(id), (d.width * 1.6).rounded(), max(d.height, 220), "\(Int((d.width * 1.6).rounded()))")
                    }
                }
            }
        }
        .padding(20)
        .background(ScreenshotPage.backdrop(kind))
    }
}
