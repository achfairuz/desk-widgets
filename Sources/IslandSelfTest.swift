import AppKit

// MARK: - `DeskWidgets --selftest island`
//
// Aturan Dynamic Island tanpa jendela: kejadian mana yang melebarkan, kapan kembali kompak, isi per profil,
// isi pil kompak, posisi/lebar untuk layar dengan dan tanpa notch, dan config `island` (default nyala).
// Tidak menulis config / UserDefaults; AuditStore membaca file sementara.
@MainActor
enum IslandSelfTest {
    static func run() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }
        let now = Date()
        func item(_ id: String, _ status: String, _ task: String = "Tugas") -> AuditItem {
            AuditItem(id: id, area: "", task: task, scale: "", priority: "Sedang", status: status)
        }
        func ev(_ k: IslandKind, _ id: String = "x") -> IslandEvent { IslandEvent(id: id, kind: k, title: "t", detail: "d") }

        // Profil: isi per profil
        for k in IslandKind.allCases {
            expect(IslandRules.allows(k, .developer) == (k != .schedule), "developer: \(k.rawValue) \(k == .schedule ? "tidak " : "")tampil")
            for p in [ProfileKind.marketing, .design] {
                let want = [.timerDone, .taskStatus, .schedule].contains(k)
                expect(IslandRules.allows(k, p) == want, "\(p.rawValue): \(k.rawValue) \(want ? "" : "tidak ")tampil")
            }
        }
        expect(IslandKind.pmDialog.sticky && IslandKind.agent.sticky && !IslandKind.pmMessage.sticky && !IslandKind.conflict.sticky
               && !IslandKind.timerDone.sticky, "lengket: hanya pertanyaan/izin PM dan agent menunggu")

        // Keadaan
        let soon = now.addingTimeInterval(2), past = now.addingTimeInterval(-1)
        expect(IslandRules.mode(hover: false, pinned: false, sticky: [], transientUntil: nil, now: now) == .compact, "diam -> kompak")
        expect(IslandRules.mode(hover: false, pinned: false, sticky: [], transientUntil: soon, now: now) == .expanded, "kejadian baru -> melebar")
        expect(IslandRules.mode(hover: false, pinned: false, sticky: [], transientUntil: past, now: now) == .compact, "lewat beberapa detik -> kompak lagi")
        expect(IslandRules.mode(hover: false, pinned: false, sticky: [ev(.agent)], transientUntil: past, now: now) == .expanded, "agent menunggu -> tetap melebar")
        expect(IslandRules.mode(hover: true, pinned: false, sticky: [ev(.pmDialog)], transientUntil: soon, now: now) == .large, "hover -> besar (menang dari melebar)")
        expect(IslandRules.mode(hover: false, pinned: true, sticky: [], transientUntil: nil, now: now) == .large, "klik -> besar")

        // Kejadian dari selisih keadaan
        let t1 = IslandRules.taskEvents(old: [item("1", "berjalan"), item("2", "belum")],
                                        new: [item("1", "review", "Tombol"), item("2", "belum"), item("3", "berjalan")])
        expect(t1.count == 1 && t1[0].kind == .taskStatus && t1[0].title == "#1 Tombol" && t1[0].detail == "Berjalan → Review",
               "status tugas berubah -> 1 kejadian (tugas baru / tetap tidak)")
        expect(IslandRules.taskEvents(old: [item("1", "berjalan")], new: []).isEmpty, "tugas dihapus -> tanpa kejadian")
        let msg = { (id: String, kind: String?) in
            PMMessage(id: id, at: now, title: "Deploy", body: "Selesai di staging", item: nil, url: nil, kind: kind) }
        let m = IslandRules.messageEvents(known: ["a"], messages: [msg("b", "reply"), msg("a", nil)])
        expect(m.count == 1 && m[0].target == "b" && m[0].title == "Balasan PM", "kabar PM baru (deskctl reply) -> kejadian; yang lama tidak")
        expect(IslandRules.messageEvents(known: [], messages: [msg("c", nil)]).first?.title == "PM · Deploy", "deskctl notify -> \"PM · judul\"")
        let c = IslandRules.conflictEvents(old: ["2": ["app#12"]], new: ["2": ["app#12", "app#13"], "5": ["web#3"]])
        expect(c.map(\.target) == ["app#13", "web#3"], "PR konflik baru -> kejadian; konflik lama tidak")
        expect(IslandRules.conflictEvents(old: ["2": ["app#12"]], new: [:]).isEmpty, "konflik hilang -> tanpa kejadian")
        expect(IslandRules.timerEvent(wasFinished: false, finished: true, label: "#3 Tombol", total: 1500, now: now)?.detail == "#3 Tombol · 25 menit",
               "timer selesai -> kejadian")
        expect(IslandRules.timerEvent(wasFinished: true, finished: true, label: nil, total: 60, now: now) == nil
               && IslandRules.timerEvent(wasFinished: true, finished: false, label: nil, total: 60, now: now) == nil, "timer reset / tetap selesai -> tanpa kejadian")

        // Jadwal (marketing/design)
        let cal = Calendar.current
        let base = cal.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        func tev(_ id: String, _ min: Double, allDay: Bool = false) -> TimelineEvent {
            TimelineEvent(id: id, title: "[Audit] #\(id) Rapat", start: base.addingTimeInterval(min * 60), end: base.addingTimeInterval(min * 60 + 1800),
                          allDay: allDay, color: .pink, calendarName: "")
        }
        let nx = IslandRules.nextUpcoming([tev("a", -30), tev("b", 50), tev("c", 8), tev("d", 2, allDay: true)], now: base)
        expect(nx?.id == "c" && nx?.title == "#c Rapat", "jadwal berikutnya: terdekat, bukan yang lewat / seharian")
        expect(IslandRules.scheduleEvent(nx, now: base, notified: []) != nil, "jadwal mulai dalam 10 menit -> kejadian")
        expect(IslandRules.scheduleEvent(nx, now: base, notified: ["c"]) == nil, "pengingat jadwal hanya sekali")
        expect(IslandRules.scheduleEvent(IslandUpcoming(id: "b", title: "", start: base.addingTimeInterval(3000)), now: base, notified: []) == nil,
               "jadwal 50 menit lagi -> belum")

        // Lengket
        let dialog = PMDialog(kind: .permission, tabs: [], title: "Bash command", body: ["npm test"], question: "Do you want to proceed?",
                              options: [], cursor: 1, multiSelect: false)
        func agent(_ id: String, dismissed: Bool) -> AgentAlert {
            AgentAlert(id: id, pane: "p\(id)", agent: "stack-prog-1", workspace: "stack", tab: "prog-1", cwd: "", kind: "permission",
                       title: "", snippet: [], since: "", dismissed: dismissed)
        }
        let st = IslandRules.stickyEvents(dialog: dialog, agents: [agent("1", dismissed: false), agent("2", dismissed: true)], profile: .developer)
        expect(st.map(\.kind) == [.pmDialog, .agent] && st[0].title == "PM butuh izin" && st[0].detail == "Bash command · npm test"
               && st[1].detail == "stack / prog-1", "izin PM + agent menunggu (yang diabaikan di popup tidak)")
        expect(IslandRules.stickyEvents(dialog: dialog, agents: [agent("1", dismissed: false)], profile: .marketing).isEmpty,
               "marketing: tanpa PM / agent")

        // Isi kompak
        let off = IslandTimer(running: false, remaining: 1500, total: 1500, finished: false)
        let run = IslandTimer(running: true, remaining: 61.2, total: 1500, finished: false)
        let paused = IslandTimer(running: false, remaining: 600, total: 1500, finished: false)
        let done = IslandTimer(running: false, remaining: 0, total: 1500, finished: true)
        let up = IslandUpcoming(id: "u", title: "Rapat", start: now.addingTimeInterval(1200))
        let r1 = IslandRules.compact(running: [item("4", "berjalan"), item("5", "revisi")], timer: off, next: nil, profile: .developer, now: now)
        expect(r1.left == .task(id: "4", title: "Tugas", count: 2, revision: false) && r1.right == .clock, "tugas berjalan + timer mati -> jam di kanan")
        let r2 = IslandRules.compact(running: [], timer: run, next: nil, profile: .developer, now: now)
        expect(r2.left == .timer && r2.right == .timer(seconds: 62, running: true), "timer jalan -> sisa timer (dibulatkan ke atas)")
        expect(IslandRules.compact(running: [], timer: paused, next: nil, profile: .design, now: now).right == .timer(seconds: 600, running: false),
               "timer dijeda -> tetap tampil")
        let r3 = IslandRules.compact(running: [], timer: done, next: nil, profile: .developer, now: now)
        expect(r3.left == .none && r3.right == .none, "tanpa isi -> pil kecil saja")
        expect(IslandRules.compact(running: [], timer: off, next: up, profile: .marketing, now: now).left == .schedule(title: "Rapat", start: up.start),
               "marketing: jadwal dalam 1 jam di kiri")
        expect(IslandRules.compact(running: [], timer: off, next: up, profile: .developer, now: now).left == .none, "developer: tanpa jadwal")

        // Geometri
        let notchScreen = IslandScreen(frame: NSRect(x: 0, y: 0, width: 1512, height: 982), menuBarHeight: 32,
                                       notch: NSSize(width: 185, height: 32), notchMidX: 756)
        let plain = IslandScreen(frame: NSRect(x: -1920, y: 0, width: 1920, height: 1080), menuBarHeight: 24, notch: nil, notchMidX: nil)
        let lh = IslandGeometry.largeHeight(info: true, alerts: 2)
        func g(_ md: IslandMode, _ sc: IslandScreen, empty: Bool = false) -> (IslandSize, NSRect) {
            let s = IslandGeometry.size(md, empty: empty, screen: sc, largeHeight: lh)
            return (s, IslandGeometry.pillRect(s, screen: sc))
        }
        let (ne, nr) = g(.compact, notchScreen, empty: true)
        expect(ne.body == 185 && ne.height == 32 && ne.shoulder > 0 && nr.maxY == 982 && abs(nr.midX - 756) <= 0.5,
               "notch, kosong: badan pil sama persis dengan notch (+ bahu cekung kecil)")
        let (nc, ncr) = g(.compact, notchScreen)
        expect(nc.body == 185 + IslandGeometry.side * 2 && nc.height == 32 && nc.topRadius == 0 && nc.shoulder > 0
               && abs(ncr.midX - 756) <= 0.5 && ncr.maxY == 982,
               "notch, kompak: isi kiri-kanan notch, tepi atas rata menempel di tepi layar, bahu cekung")
        let (nx2, _) = g(.expanded, notchScreen), (nl, _) = g(.large, notchScreen)
        expect(nx2.body >= 380 && nx2.height == 32 + IslandGeometry.bannerHeight && nl.body >= 440 && nl.height == 32 + lh && nl.topRadius == 0
               && nc.shoulder < nx2.shoulder && nx2.shoulder <= nl.shoulder && nc.bottomRadius < nx2.bottomRadius && nx2.bottomRadius <= nl.bottomRadius,
               "notch, melebar/besar: tumbuh ke bawah dari notch, bahu dan sudut bawah membesar")
        let (pe, per) = g(.compact, plain, empty: true)
        expect(pe.width < 120 && pe.topRadius == pe.height / 2 && pe.shoulder == 0 && abs(per.midX + 960) <= 0.5 && per.maxY == 1080 - 24 - IslandGeometry.gap,
               "tanpa notch, kosong: pil kecil di tengah, tepat di bawah menu bar")
        let (pc, _) = g(.compact, plain), (pl, plr) = g(.large, plain)
        expect(pc.width > pe.width && pc.bottomRadius == pc.height / 2 && pl.width == IslandGeometry.largeBody && pl.shoulder == 0
               && pl.topRadius == pl.bottomRadius && plr.maxY == per.maxY, "tanpa notch: kapsul mengambang, kompak/besar di posisi yang sama")
        var hidden = plain; hidden.menuBarHeight = 0
        expect(g(.compact, hidden).1.maxY == 1080 - IslandGeometry.gap, "menu bar disembunyikan -> dekat tepi atas")
        var mids: Set<CGFloat> = []
        for sc in [notchScreen, plain] {
            for md in IslandMode.allCases {
                for empty in [false, true] where md == .compact || !empty {
                    let (sz, r) = g(md, sc, empty: empty)
                    let pf = IslandGeometry.panelFrame(sz, screen: sc)
                    let ok = pf.maxY == r.maxY && pf.minX <= r.minX - 8 && pf.maxX >= r.maxX + 8 && pf.minY <= r.minY - 8
                        && Int(pf.width) % 2 == 0 && pf.minX == pf.minX.rounded()
                    expect(ok, "panel \(sc.notch == nil ? "tanpa" : "dengan") notch \(md.title)\(empty ? " kosong" : ""): pil + ruang overshoot, atas rata, lebar genap")
                    mids.insert(pf.midX - (sc.notchMidX ?? sc.frame.midX))
                }
            }
        }
        expect(mids.count == 1, "pusat panel sama di semua keadaan (pil tidak bergeser saat morph)")
        expect(IslandRules.hoverIn >= 0.1 && IslandRules.hoverIn <= 0.15 && IslandRules.hoverOut >= 0.25 && IslandRules.hoverOut <= 0.35,
               "hover: masuk tertunda ±120 ms, keluar dengan tenggang ±300 ms")
        expect(IslandGeometry.largeHeight(info: false, alerts: 0) < IslandGeometry.largeHeight(info: true, alerts: 0)
               && IslandGeometry.largeHeight(info: true, alerts: 9) == IslandGeometry.largeHeight(info: true, alerts: 5),
               "kartu besar: tinggi ikut isi, daftar peringatan maks \(IslandRules.maxAlertRows) baris + \"lagi\"")
        if let s = NSScreen.screens.first {
            let i = IslandScreen.of(s)
            print("info  layar utama \(Int(i.frame.width))x\(Int(i.frame.height)) menu bar \(Int(i.menuBarHeight)) notch \(i.notch.map { "\(Int($0.width))x\(Int($0.height))" } ?? "tidak ada")")
        }

        // IslandCenter: melebar lalu kembali kompak, hover, abaikan, profil
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deskwidgets-island-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let center = IslandCenter(timer: TimerStore(), audit: AuditStore(fileURL: tmp), timeline: nil, profile: .developer)
        center.setScreen(plain)
        center.refresh()
        expect(center.mode == .compact && center.size.width < 120, "center: mulai kompak, pil kecil")
        let b0 = center.bounce
        center.push([ev(.taskStatus, "a"), ev(.pmMessage, "b")])
        expect(center.mode == .expanded && center.banner?.id == "b" && center.bannerExtra == 1, "center: kejadian -> melebar, yang terbaru + \"+1\"")
        expect(center.bounce == b0 + 1, "center: kejadian baru -> pil memantul sekali")
        RunLoop.main.run(until: Date().addingTimeInterval(IslandRules.expandSeconds + 0.3))
        expect(center.mode == .compact && center.banner == nil, "center: kembali kompak setelah \(Int(IslandRules.expandSeconds)) dtk")
        center.setHover(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        expect(center.mode == .large, "center: hover -> besar")
        center.setHover(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        expect(center.mode == .compact, "center: keluar hover -> kompak")
        center.pin()
        expect(center.mode == .large, "center: klik -> besar")
        center.setHover(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        center.preview(mode: .compact, transient: nil, sticky: [ev(.agent, "agent:1")], conflicts: [], next: nil, screen: plain)
        expect(center.mode == .expanded, "center: agent menunggu -> melebar")
        center.dismiss(ev(.agent, "agent:1"))
        expect(center.mode == .compact && center.alerts.count == 1, "center: diabaikan -> kompak, tetap di daftar")
        let mk = IslandCenter(timer: TimerStore(), audit: AuditStore(fileURL: tmp), timeline: nil, profile: .marketing)
        mk.push([ev(.pmMessage), ev(.conflict)])
        expect(mk.mode == .compact && mk.banner == nil, "center marketing: kabar PM / konflik tidak melebarkan")
        mk.push([ev(.timerDone)])
        expect(mk.mode == .expanded, "center marketing: timer selesai melebarkan")

        // Config: default nyala untuk config lama maupun baru, semua profil
        let d = UserDefaults(suiteName: "deskwidgets.selftest.island.\(ProcessInfo.processInfo.processIdentifier)")!
        func cfg(_ o: [String: Any]) -> ConfigValue { AppConfig.parse(o, defaults: d) }
        expect(cfg([:]).isEnabled("island") && cfg(["org": "o"]).isEnabled("island"), "config lama: island nyala")
        expect(cfg(["version": 2, "widgets": ["enabled": ["audit"]]]).isEnabled("island"), "config baru tanpa island di daftar: nyala")
        expect(cfg(["version": 2, "profile": ["name": "design"]]).isEnabled("island"), "profil design: nyala")
        let offCfg = cfg(["version": 2, "widgets": ["enabled": ["audit", "island"], "disabled": ["Dynamic-Island"]]])
        expect(!offCfg.isEnabled("island") && offCfg.isEnabled("audit"), "widgets.disabled -> mati (menang dari enabled)")
        expect(WidgetID.normalize("dynamic-island") == "island" && !ProfileKind.developer.available.contains("island"),
               "alias + tidak masuk daftar widget per profil")

        print(fails == 0 ? "island: semua lulus" : "island: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }

    /// `--selftest island-live [folder]`: panel sungguhan di layar utama selama ±4 dtk (kompak → melebar → besar),
    /// cek posisi/level/fokus, dan (bila diberi folder) screencapture area island. Tanpa kalender, notifikasi, config.
    static func live(_ dir: String) -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }
        NSApplication.shared.setActivationPolicy(.accessory)
        let timer = TimerStore()
        timer.totalSeconds = 1500; timer.remaining = 1062; timer.running = true       // tampilan saja, tanpa ticker
        let c = IslandController(timer: timer, audit: AuditStore(), timeline: nil)
        c.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        guard let p = c.testPanel, let screen = NSScreen.screens.first else { print("GAGAL panel tidak dibuat"); return 1 }
        let sc = IslandScreen.of(screen)
        func shot(_ name: String) {
            guard !dir.isEmpty else { return }
            let f = p.frame
            let y = screen.frame.maxY - f.maxY
            let out = (dir as NSString).appendingPathComponent(name)
            let t = Process()
            t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            t.arguments = ["-x", "-R", "\(Int(f.minX - 40)),\(Int(y)),\(Int(f.width + 80)),\(Int(f.height + 30))", out]
            try? t.run(); t.waitUntilExit()
            print("info  \(out) (exit \(t.terminationStatus))")
        }
        print("info  layar \(Int(sc.frame.width))x\(Int(sc.frame.height)) notch \(sc.notch.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-") panel \(p.frame)")
        expect(p.isVisible && !p.isKeyWindow && !NSApp.isActive, "panel tampil tanpa mengambil fokus")
        expect(p.level.rawValue > Int(CGWindowLevelForKey(.mainMenuWindow)), "di atas menu bar")
        expect(p.collectionBehavior.contains(.canJoinAllSpaces) && p.collectionBehavior.contains(.stationary)
               && p.collectionBehavior.contains(.ignoresCycle), "ikut semua Space, tidak di Mission Control / siklus jendela")
        let pill = IslandGeometry.pillRect(c.center.size, screen: sc)
        expect(p.frame == IslandGeometry.panelFrame(c.center.size, screen: sc) && p.frame.contains(pill), "bingkai panel = pil + ruang overshoot")
        if sc.notch != nil {
            expect(pill.maxY == screen.frame.maxY && abs(pill.midX - (sc.notchMidX ?? 0)) < 0.5, "menempel di notch")
        } else {
            expect(pill.maxY == screen.frame.maxY - sc.menuBarHeight - IslandGeometry.gap, "tepat di bawah menu bar")
        }
        shot("live-compact.png")
        c.center.push([IslandEvent(id: "live", kind: .timerDone, title: "Waktu habis!", detail: "Timer 25 menit selesai")])
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        expect(c.center.mode == .expanded && p.frame.height >= c.center.size.height, "melebar: panel ikut membesar")
        shot("live-expanded.png")
        c.center.pin()
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        let wantLarge = IslandGeometry.panelFrame(c.center.size, screen: sc)
        expect(c.center.mode == .large && p.frame == wantLarge, "besar: panel pas \(p.frame) = \(wantLarge)")
        shot("live-large.png")
        c.center.setHover(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        expect(c.center.mode == .expanded, "keluar hover sebelum kejadian habis -> melebar lagi")
        let deadline = Date().addingTimeInterval(IslandRules.expandSeconds)
        while c.center.mode != .compact && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let mid = p.frame
        RunLoop.main.run(until: Date().addingTimeInterval(IslandRules.settle + 0.2))
        expect(mid.height > IslandGeometry.panelFrame(c.center.size, screen: sc).height,
               "kompak lagi: panel tetap besar selama morph (pil tidak terpotong)")
        let wantCompact = IslandGeometry.panelFrame(c.center.size, screen: sc)
        expect(c.center.mode == .compact && p.frame == wantCompact, "kembali kompak: panel mengecil setelah animasi \(p.frame) = \(wantCompact)")
        c.stop()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        expect(!p.isVisible, "dimatikan: panel hilang")
        print(fails == 0 ? "island-live: semua lulus" : "island-live: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }
}

