import SwiftUI
import AppKit

// MARK: - `DeskWidgets --render-screenshots <folder>`
//
// Render widget Audit, Timer, Catatan dan Prompt untuk setiap tema ke <folder>/macos-<tema>.png lalu keluar.
// `--profile <developer|marketing|design|all>` (default: profil di config.json): profil lain dirender ke
// <folder>/macos-<profil>-<tema>.png dengan widget profil itu (Marketing: Tugas manual, Target/KPI, Tautan Cepat;
// Desain: Tugas manual, Palet Warna, Moodboard), dari links.json / kpi.json / palette.json / moodboard.dir.
// `--detail <id>` (boleh berulang): popup detail tugas itu juga, ke <folder>/macos-<tema>-detail-<id>.png.
// `--agents`: panel "Agent butuh kamu" dari agent-attention.json di folder data, ke <folder>/macos-<tema>-agents.png.
// Jendela offscreen yang tidak pernah ditampilkan (tidak di-orderFront, policy .prohibited); ImageRenderer tidak
// dipakai karena tidak menggambar NSViewRepresentable / List. Pakai bersama DESKWIDGETS_HOME=<folder data contoh>: semua data dibaca dari
// sana. Tidak menulis config.json, tidak mengubah tema/UserDefaults, tidak memakai wallpaper (latar = gradien).
// Widget Kalender/Jadwal tidak ikut karena membaca Kalender macOS (izin).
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
            render(to: dir, details: details, agents: args.contains("--agents"), profiles: profiles)
        }
        exit(code)
    }

    @MainActor
    static func render(to dir: URL, details: [String] = [], agents: Bool = false,
                       profiles: [ProfileKind] = [.developer]) -> Int32 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let audit = AuditStore()
        let timer = TimerStore()
        let notes = NotesStore()
        let prompt = PromptStore()
        let extra = ScreenshotPage.Extra(links: LinksStore(watch: false), kpi: KPIStore(watch: false),
                                         palettes: PaletteStore(watch: false), moodboard: MoodboardStore(watch: false))
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failed = false
        var jobs: [(ThemeKind, String, AnyView)] = []
        if agents { AgentAttentionWatcher.shared.preview(AgentAttention.readState().alerts) }
        PRConflictWatcher.shared.preview()   // badge "Konflik" dari pr-conflicts.json di folder data (tanpa cek gh)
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
                         AnyView(ScreenshotPage(kind: kind, audit: audit, timer: timer, notes: notes, prompt: prompt)
                            .environment(\.palette, kind.palette))))
            for id in details {
                jobs.append((kind, "macos-\(kind.rawValue)-detail-\(id).png",
                             AnyView(AuditDetailCard(audit: audit, id: id, promptAvailable: true)
                                .padding(20).background(ScreenshotPage.backdrop(kind))
                                .environment(\.palette, kind.palette))))
            }
        }
        for (kind, name, page) in jobs {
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
                failed = true
                continue
            }
            host.cacheDisplay(in: host.bounds, to: rep)
            win.close()
            guard let png = rep.representation(using: .png, properties: [:]) else {
                print("GAGAL: \(out.lastPathComponent)")
                failed = true
                continue
            }
            do {
                try png.write(to: out)
                print("\(out.path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
            } catch {
                print("GAGAL: \(out.path): \(error)")
                failed = true
            }
        }
        return failed ? 1 : 0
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
        let palettes: PaletteStore
        let moodboard: MoodboardStore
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
                sized("links", LinksWidget(store: e.links))
            case (.design, let e?):
                VStack(spacing: 2) {
                    sized("audit", AuditWidget(store: audit))
                    sized("palette", PaletteWidget(store: e.palettes))
                }
                sized("moodboard", MoodboardWidget(store: e.moodboard))
            default:
                VStack(spacing: 2) {
                    sized("audit", AuditWidget(store: audit))
                    sized("prompt", PromptWidget(store: prompt, audit: audit))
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
