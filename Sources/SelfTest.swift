import Foundation

// MARK: - Uji tanpa UI: `DeskWidgets --selftest [nama…]`
//
// Tidak membuka jendela, tidak menulis UserDefaults. Pakai bersama DESKWIDGETS_HOME=<folder sementara>.
// - config   : cetak config efektif (backend, target, widget aktif, template, prefix, repo)
// - pr <teks>: kunci PR + label + URL untuk teks bebas ("app#12", "web#3", URL GitHub)
// - backend <teks>: perintah yang akan dijalankan backend saat ini untuk kirim / tombol / baca (tidak dijalankan)
// - send <teks>: kirim sungguhan lewat backend saat ini (untuk uji dengan target sementara)
// - read     : baca layar lewat backend saat ini
// - hook     : popup dari pm-hook-event.json
// - status   : status agent lewat backend saat ini
// - agents [file]: jenis dialog dari layar di file; tanpa file: pindai pane herdr yang blocked (hanya baca, state
//              tidak ditulis)
// - profiles : aturan profil (widget bawaan, widgets.byProfile, widget developer tidak ikut ke profil lain), layout
//              per profil (lengkap, tidak tumpang-tindih), kunci posisi, parser data widget baru, dan tugas mode
//              manual (tambah / ubah status / hapus) di folder sementara
// - ideas    : widget Rencana Ide (target, urutan kelompok, parser, config default nyala, layout, tambah / ubah /
//              hapus / jadikan tugas, pencocokan repo "Terapkan") di folder sementara; lihat IdeasSelfTest.swift
// - editkeys : ⌘X ⌘C ⌘V ⌘A ⌘Z di kotak teks jendela widget / panel (app tanpa menu Edit); lihat EditKeysSelfTest.swift
// - conflicts: PR yang dipantau dari audit.json (owner/repo) + uji aturan konflik (classify/merge) tanpa gh dan
//              tanpa menulis state; `conflicts check`: cek sungguhan lewat gh (menulis pr-conflicts.json di folder data)
// - drag     : drag widget (snap, hit-test pegangan di ketiga tema, event mouse buatan, kunci posisi); lihat
//              DragSelfTest.swift. Jendela offscreen, mouse sungguhan tidak disentuh
// - tools    : widget alat per profil + FlowLayout; lihat ProfileToolsSelfTest.swift
// - resize   : ukuran kartu (kunci, batas, tarik pegangan sudut, kunci posisi); lihat ProfileToolsSelfTest.swift
// - routing  : rute balasan ke pane asal / sesi PM aktif / terminal.target (follow active|fixed), popup hook per
//              pane, fallback pane yang ditutup; murni (tanpa herdr), file sementara di folder temp
// - route [send <teks> | answer <teks>]: rute sungguhan dari pm-sessions.json / pm-hook-event.json di folder data
//              (cek pane lewat herdr). `send`: kirim seperti widget Prompt; `answer`: balas popup hook terbaru ke
//              pane asalnya. Untuk uji dengan DESKWIDGETS_HOME sementara + pane uji
// - promptchips: chip tugas widget Prompt per tanggal (urutan kelompok, label Hari ini/Kemarin/9 Des/tahun, Lainnya)
// - mcp      : submenu MCP + form Tambah MCP (arg: file PNG jendela); lihat MCPHubSelfTest.swift
// - island   : aturan Dynamic Island (kejadian yang melebarkan, kembali kompak, isi per profil, posisi/lebar
//              dengan dan tanpa notch, config default nyala); lihat IslandSelfTest.swift
// - mobilepair : "Sambungkan HP" (kode 6 digit, file 600, isi QR sesuai docs/mobile-api.md); pakai DESKWIDGETS_HOME sementara
// - relay    : relay HP (amplop AES-GCM, anti-ulangan, potongan, batasan path) dengan transport loopback
// - voice    : bot "suara PM" (`say` → PCM → audio source tiruan, antrean, potong, keluar sendiri), tanpa Agora
enum SelfTest {
    static func runIfRequested() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--selftest" else { return }
        AppConfig.shared.readOnly = true
        let rest = Array(args.dropFirst())
        let cmd = rest.first ?? "config"
        let arg = rest.dropFirst().joined(separator: " ")
        let code = MainActor.assumeIsolated { run(cmd, arg) }
        exit(code)
    }

    @MainActor
    static func run(_ cmd: String, _ arg: String) -> Int32 {
        let c = AppConfig.shared.value
        switch cmd {
        case "config":
            print("data      : \(AppPaths.support.path)")
            print("legacy    : \(c.legacy)")
            print("backend   : \(c.backend.rawValue)  target=\(c.target.isEmpty ? "(kosong)" : c.target)  label=\(Backends.current(c).label)")
            print("profil    : \(c.profile.rawValue) (\(c.profile.title))")
            print("widgets   : \(c.profile.available.filter(c.isEnabled).joined(separator: ","))")
            if let d = c.moodboardDir { print("moodboard : \(d)") }
            print("prefix    : \(PromptStore.prefix(item: "7")) | \(PromptStore.prefix(item: nil))")
            print("templates : \(c.templates.map { "\($0.label)=\($0.text)" }.joined(separator: " | "))")
            print("calendar  : \(c.calendarName)")
            print("wallpaper : \(c.wallpaperDir ?? "(tidak diganti)")")
            print("tema      : \(c.themeName ?? "(bawaan)")")
            print("emulator  : adb=\(c.adbPath.isEmpty ? "(auto)" : c.adbPath) device=\(c.emulatorDevice.isEmpty ? "(auto)" : c.emulatorDevice)")
            print("default   : \(c.defaultRepo)")
            for r in c.repos { print("repo      : \(r.owner)/\(r.name) label=\(r.label)") }
            print("message   : \(PromptStore.message(item: "7", text: "halo\nbaris 2", images: ["/tmp/a b.png"]).debugDescription)")
        case "profiles":
            return profiles()
        case "ideas":
            return ideas()
        case "editkeys":
            return editKeys()
        case "routing":
            return routing()
        case "route":
            let sessions = PMRouter.readSessions()
            for (i, s) in sessions.enumerated() { print("\(i == 0 ? "*" : " ") \(s.pane) \(s.backend.rawValue) \(s.label)") }
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.first == "answer" {
                let b = Backends.current(c)
                guard let d = PMDialogWatcher.pickHook(PMDialogWatcher.readHookEvents(), mode: "always", canRead: b.canRead,
                                                       canSendKeys: b.canSendKeys, watchedPane: nil).dialog else {
                    print("tidak ada popup hook"); return 1
                }
                let r = PMSessionStore.resolveLive(c, origin: d.origin, pick: nil, sessions: sessions)
                print("popup \(d.hookID ?? "-") dari \(d.origin?.label ?? "-") -> \(r.backend.label) (\(r.source.rawValue))\(r.note.map { "  catatan: " + $0 } ?? "")")
                let text = parts.count > 1 ? parts[1] : "ok"
                if let e = r.backend.sendLiteral(text, dryRun: false) ?? r.backend.sendKeys([.enter], dryRun: false) { print("GAGAL: \(e)"); return 1 }
                PMDialogWatcher.removeHookEvent(d.hookID ?? "")
                print("terkirim: \(text.debugDescription)")
                return 0
            }
            let r = PMSessionStore.resolveLive(c, origin: nil, pick: nil, sessions: sessions)
            print("prompt -> \(r.backend.label) (\(r.source.rawValue)) \(r.shortLabel)")
            if parts.first == "send" {
                let text = parts.count > 1 ? parts[1] : "ok"
                // Pane uji menjalankan `cat`, bukan agent: kirim teks + Enter lewat pane send-text/send-keys.
                if let e = r.backend.sendLiteral(text, dryRun: false) ?? r.backend.sendKeys([.enter], dryRun: false) { print("GAGAL: \(e)"); return 1 }
                print("terkirim: \(text.debugDescription)")
            }
        case "conflicts":
            for t in PRConflicts.targets() { print("target #\(t.item) \(t.pr) -> \(t.owner)/\(t.repo)#\(t.number)") }
            var fails = 0
            func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }
            let pr = { (m: Any, ms: String, st: String, merged: Bool) -> String in
                PRConflicts.classify(["mergeable": m, "mergeable_state": ms, "state": st, "merged": merged]).state }
            expect(pr(false, "dirty", "open", false) == "conflict", "dirty -> conflict")
            expect(pr(NSNull(), "dirty", "open", false) == "conflict", "null + dirty -> conflict")
            expect(pr(true, "clean", "open", false) == "clean", "clean -> clean")
            expect(pr(NSNull(), "unknown", "open", false) == "unknown", "null -> unknown")
            expect(pr(NSNull(), "unknown", "closed", true) == "merged", "merged -> merged")
            expect(pr(false, "dirty", "closed", false) == "closed", "closed -> closed")
            let t = [PRConflicts.Target(item: "2", pr: "app#12", owner: "o", repo: "app", number: "12")]
            let a = PRConflicts.merge([], t, ["app#12": ["state": "conflict"]], now: "T1")
            expect(a.fresh.count == 1, "konflik baru -> notifikasi")
            let b = PRConflicts.merge(a.entries, t, ["app#12": ["state": "conflict"]], now: "T2")
            expect(b.fresh.isEmpty && b.entries[0]["since"] as? String == "T1", "konflik sama -> tidak notifikasi lagi")
            let n = PRConflicts.merge(b.entries, t, ["app#12": ["state": "unknown"]], now: "T3")
            expect(n.entries[0]["state"] as? String == "conflict", "null -> state lama")
            let e = PRConflicts.merge(b.entries, t, ["app#12": ["error": "404"]], now: "T3")
            expect(e.entries[0]["state"] as? String == "conflict", "gagal -> state lama")
            let c2 = PRConflicts.merge(b.entries, t, ["app#12": ["state": "clean"]], now: "T4")
            expect(c2.entries[0]["state"] as? String == "clean", "bersih -> badge hilang")
            expect(PRConflicts.merge(b.entries, [], [:]).entries.isEmpty, "tidak dipantau lagi -> dibuang")
            expect(PRConflicts.keys(status: "selesai", pr: "app#12").isEmpty, "selesai -> tidak dipantau")
            if fails > 0 { return 1 }
            if arg == "check" {
                let fresh = PRConflicts.check(PRConflicts.settings())
                let st = PRConflicts.readState()
                print("problem   : \(st["problem"] as? String ?? "-")  checkedAt=\(st["checkedAt"] as? String ?? "-")  baru=\(fresh.count)")
                for e in PRConflicts.entries(st) {
                    print("#\(PRConflicts.itemID(e)) \(e["pr"] as? String ?? "") \(e["state"] as? String ?? "")\((e["error"] as? String).map { "  ! " + $0 } ?? "")")
                }
            }
        case "pr":
            for k in AuditDetail.prNumbers(arg) {
                print("\(k) -> \(AuditDetail.prLabel(k)) -> \(AuditDetail.prURL(k)?.absoluteString ?? "nil")")
            }
        case "backend":
            let b = Backends.current(c)
            print("backend \(b.label) canRead=\(b.canRead) canSendKeys=\(b.canSendKeys) problem=\(b.problem() ?? "-")")
            print("# send"); b.sendCommands(arg).forEach { print($0) }
            print("# keys down,enter,esc"); b.keyCommands([.down, .enter, .esc]).forEach { print($0) }
            print("# literal"); b.literalCommands(arg).forEach { print($0) }
            for m in [ReadMode.visibleANSI, .recent, .bottom(40)] { print("# read \(m)"); print(b.readCommand(m).map { "\($0)" } ?? "(tidak didukung)") }
            print("# focus"); b.focusCommands().forEach { print($0) }
        case "send":
            let b = Backends.current(c)
            let msg = PromptStore.message(item: nil, text: arg.replacingOccurrences(of: "\\n", with: "\n"))
            if let e = b.send(msg, dryRun: false) { print("GAGAL: \(e)"); return 1 }
            print("terkirim ke \(b.label): \(msg.debugDescription)")
        case "keys":
            let b = Backends.current(c)
            let keys = arg.split(separator: ",").compactMap { TermKey(rawValue: String($0)) }
            if let e = b.sendKeys(keys, dryRun: false) { print("GAGAL: \(e)"); return 1 }
            print("tombol terkirim: \(keys.map(\.rawValue))")
        case "read":
            switch Backends.current(c).read(.recent) {
            case .success(let s): print(s)
            case .failure(let e): print("GAGAL: \(e.message)"); return 1
            }
        case "status":
            switch Backends.current(c).status() {
            case .success(let s): print("status: \(s)")
            case .failure(let e): print("GAGAL: \(e.message)"); return 1
            }
        case "inputstate":
            print("input: \(PromptStore.readInputState(backend: Backends.current(c)))")
        case "hook":
            let b = Backends.current(c)
            guard let d = PMDialogWatcher.shared.hookDialog(canRead: b.canRead, canSendKeys: b.canSendKeys) else {
                print("hook: tidak ada popup (canRead=\(b.canRead), event tidak ada / kedaluwarsa / pm.hookPopups)"); return 0
            }
            print("hook: kind=\(d.kind) title=\(d.title ?? "-") question=\(d.question.debugDescription)")
            print("      options=\(d.options.map { "\($0.number).\($0.label)\($0.isOther ? "(teks)" : "")" }) answerable=\(d.answerable) note=\(d.note ?? "-") canCancel=\(b.canSendKeys)")
        case "osascripts":     // osascripts <folder>: tulis skrip AppleScript backend terminal (untuk osacompile)
            for app in ["Terminal", "iTerm2"] {
                let b = AppleTerminalBackend(target: "", app: app)
                try? b.writeScript.write(toFile: arg + "/\(app)-write.applescript", atomically: true, encoding: .utf8)
                try? b.focusScript.write(toFile: arg + "/\(app)-focus.applescript", atomically: true, encoding: .utf8)
            }
            print("ditulis ke \(arg)")
        case "agents":
            if !arg.isEmpty {
                guard let screen = try? String(contentsOfFile: arg, encoding: .utf8) else { print("tidak bisa membaca \(arg)"); return 1 }
                let d = AgentAttention.classify(screen)
                print("kind=\(d.kind) title=\(d.title.debugDescription) snippet=\(d.snippet)")
                return 0
            }
            let s = AgentAttention.settings()
            print("settings: enabled=\(s.enabled) interval=\(s.interval) kinds=\(s.kinds) notify=\(s.notify)")
            guard let found = AgentAttention.scan(c) else { print("GAGAL: herdr tidak bisa ditanya (\(c.herdrPath))"); return 1 }
            if found.isEmpty { print("tidak ada agent yang menunggu") }
            for f in found {
                print("\(f.pane) \(f.agent) [\(f.workspace)/\(f.tab)] kind=\(f.dialog.kind) snippet=\(f.dialog.snippet)")
            }
        case "messages":
            PMMessageStore.shared.reload(notify: false)
            for m in PMMessageStore.shared.messages {
                print("\(m.kind ?? "notify") item=\(m.item ?? "-") title=\(m.title.debugDescription) body=\(m.body.debugDescription)")
            }
        case "drag":
            return DragSelfTest.run()
        case "island":
            return IslandSelfTest.run()
        case "promptchips":
            return promptChips()
        case "mcp":
            return MCPSelfTest.run(arg)
        case "tools":
            return ProfileToolsSelfTest.tools()
        case "resize":
            return ProfileToolsSelfTest.resize()
        case "mobilepair":
            return MobilePair.selfTest()
        case "relay":
            return RelaySelfTest.run()
        case "voice":
            return VoiceSelfTest.run()
        case "island-live":
            return IslandSelfTest.live(arg)
        default:
            print("selftest tidak dikenal: \(cmd)"); return 2
        }
        return 0
    }

    /// `--selftest profiles`: semua aturan profil tanpa UI; file uji ditulis ke folder sementara, bukan folder data.
    /// Layar palsu pane lain untuk popup hook (permission_prompt juga dikirim Claude Code untuk AskUserQuestion).
    static let askScreen = """
    ⏺ Satu keputusan dulu sebelum lanjut.
    ────────────────────────────────────────────────────────────────────────────────
     ☐ Deploy

    Ke lingkungan mana build ini di-deploy?

    ❯ 1. Staging
         Aman untuk uji
      2. Production
         Pengguna sungguhan
      3. Keduanya
         Staging dulu, lalu production
      4. Type something.
    ────────────────────────────────────────────────────────────────────────────────
      5. Chat about this

    Enter to select · ↑/↓ to navigate · Esc to cancel
    """
    static let permScreen = """
    ────────────────────────────────────────────────────────────────────────────────
     Bash command

       npm test
       Run the test suite

     Do you want to proceed?
     ❯ 1. Yes
       2. Yes, and don't ask again for npm test commands in /tmp/x
       3. No, and tell Claude what to do differently (esc)

     Esc to cancel · Tab to amend · ctrl+e to explain
    """
    static let idleScreen = """
    ⏺ Sudah: Staging dipilih, deploy berjalan.
      1. build selesai
      2. upload selesai

    ────────────────────────────────────────────────────────────────────────────────
    > 
    ────────────────────────────────────────────────────────────────────────────────
      ? for shortcuts
    """

    /// Popup hook dibaca dari layar pane asal: pertanyaan / izin / sudah dijawab / tidak terbaca.
    @MainActor
    static func hookScreens(_ expect: (Bool, String) -> Void, evA: [String: Any], evB: [String: Any], now: Date, rules: PMRules) {
        // evB = pane bug-2 (w1:p40), bukan pane yang layarnya dibaca widget (w1:p34).
        func pick(_ screens: [String: String?]) -> (dialog: PMDialog?, others: Int) {
            PMDialogWatcher.pickHook([evA, evB], mode: "auto", canRead: true, canSendKeys: true, watchedPane: "w1:p34", now: now,
                                     rules: rules, screen: { o in screens[o.pane] ?? nil })
        }
        var h = pick(["w1:p40": askScreen])
        let q = h.dialog
        expect(q?.kind == .question && q?.fallback == false && q?.question == "Ke lingkungan mana build ini di-deploy?",
               "hook + layar AskUserQuestion pane lain -> popup pertanyaan (bukan izin)")
        expect(q?.options.map(\.label) == ["Staging", "Production", "Keduanya", "Type something."] && q?.hasOther == true
               && q?.options.first?.detail == "Aman untuk uji" && q?.cursor == 1 && q?.answerable == true,
               "4 opsi asli + deskripsi + \"Type something\" (Chat about this tidak ikut)")
        expect(q?.origin?.pane == "w1:p40" && q?.origin?.label == "audit" && q?.hookID == "b" && q?.source == .screen,
               "origin = pane asal, hookID tetap, dijawab dengan tombol (sumber layar)")
        expect(q?.title == "Deploy", "header tab pertanyaan jadi judul")
        h = pick(["w1:p40": permScreen])
        expect(h.dialog?.kind == .permission && h.dialog?.title == "Bash command" && h.dialog?.options.count == 3
               && h.dialog?.question == "Do you want to proceed?" && h.dialog?.origin?.pane == "w1:p40",
               "hook + layar \"Do you want to proceed?\" -> popup izin dengan opsi asli")
        h = pick(["w1:p40": idleScreen])
        expect(h.dialog == nil, "hook + layar tanpa dialog (sudah dijawab) -> tidak ada popup")
        let multi = askScreen.replacingOccurrences(of: "1. Staging", with: "1. [ ] Staging")
            .replacingOccurrences(of: "2. Production", with: "2. [ ] Production")
        h = pick(["w1:p40": multi])
        expect(h.dialog?.multiSelect == true && h.dialog?.answerable == false, "multi-select -> jawab di terminal")
        h = pick([:])
        expect(h.dialog?.fallback == true && h.dialog?.options.isEmpty == true && h.dialog?.heading == "PM butuh tanggapan"
               && h.dialog?.origin?.pane == "w1:p40",
               "layar pane asal tidak terbaca -> popup netral \"PM butuh tanggapan\" tanpa Enter")
        // Dua sesi: yang tidak terbaca netral, yang terbaca pertanyaan; yang sudah dijawab tidak dihitung menunggu.
        h = PMDialogWatcher.pickHook([evA, evB], mode: "always", canRead: false, canSendKeys: true, watchedPane: nil, now: now,
                                     rules: rules, screen: { o in o.pane == "w1:p40" ? askScreen : idleScreen })
        expect(h.dialog?.kind == .question && h.others == 0, "sesi lain yang layarnya tanpa dialog tidak ikut menunggu")
        let r = PMDialogWatcher.resolveHooks([PMDialogWatcher.dialog(fromHook: evA, canSendKeys: true, now: now)!]) { _ in idleScreen }
        expect(r.dialog == nil && r.gone == ["a"], "event yang layarnya tanpa dialog dilaporkan (dibersihkan setelah dijawab)")
        // Event tanpa pane asal: tidak ada layar untuk dibaca -> netral.
        let noPane: [String: Any] = ["id": "n", "at": evA["at"]!, "type": "permission_prompt", "message": "Claude needs your permission"]
        h = PMDialogWatcher.pickHook([noPane], mode: "always", canRead: false, canSendKeys: true, watchedPane: nil, now: now,
                                     rules: rules, screen: { _ in askScreen })
        expect(h.dialog?.fallback == true && h.dialog?.options.isEmpty == true, "event tanpa pane -> netral, tanpa tombol")
        // Signature dialog layar dari hook: isi, bukan id event (pertanyaan berikutnya = dialog baru).
        let q2 = PMDialogWatcher.resolveHook(PMDialogWatcher.dialog(fromHook: evB, canSendKeys: true, now: now)!,
                                             screen: askScreen.replacingOccurrences(of: "Ke lingkungan mana", with: "Kapan"))
        expect(q2 != nil && q2?.signature != q?.signature, "pertanyaan berikutnya di pane yang sama -> signature baru")
    }

    /// `--selftest routing`: aturan rute tanpa memanggil herdr (pane hidup/mati dipalsukan).
    @MainActor
    static func routing() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }
        var c = AppConfig.shared.value
        c.backend = .herdr
        c.target = "w1:p2E"
        c.follow = .active
        let widget = PMSession(pane: "w1:p34", backend: .herdr, tab: "widget")
        let audit = PMSession(pane: "w1:p40", backend: .herdr, tab: "audit")
        var dead: Set<String> = []
        let alive: (BackendKind, String) -> Bool? = { _, p in !dead.contains(p) }

        var r = PMRouter.resolve(c, origin: nil, pick: nil, sessions: [], alive: alive)
        expect(r.source == .config && r.backend.target == "w1:p2E", "belum ada sesi -> terminal.target")
        r = PMRouter.resolve(c, origin: nil, pick: nil, sessions: [widget, audit], alive: alive)
        expect(r.source == .active && r.backend.target == "w1:p34" && r.shortLabel == "→ widget", "prompt baru -> sesi aktif (→ widget)")
        r = PMRouter.resolve(c, origin: nil, pick: "w1:p40", sessions: [widget, audit], alive: alive)
        expect(r.source == .picked && r.backend.target == "w1:p40", "sesi dipilih di widget -> sesi itu")
        let o = PaneOrigin(pane: "w1:p40", tab: "audit")
        r = PMRouter.resolve(c, origin: o, pick: nil, sessions: [widget, audit], alive: alive)
        expect(r.source == .origin && r.backend.target == "w1:p40", "jawaban popup/kabar -> pane asal, bukan sesi aktif")
        dead = ["w1:p40"]
        r = PMRouter.resolve(c, origin: o, pick: nil, sessions: [widget, audit], alive: alive)
        expect(r.source == .active && r.backend.target == "w1:p34" && r.originGone && (r.note ?? "").contains("audit"),
               "pane asal ditutup -> teks ke sesi aktif + catatan")
        r = PMRouter.resolve(c, origin: o, pick: nil, sessions: [widget, audit], keysOnly: true, alive: alive)
        expect(r.originGone && r.backend.target == "w1:p40", "pane asal ditutup -> tombol TIDAK dialihkan")
        r = PMRouter.resolve(c, origin: nil, pick: nil, sessions: [audit, widget], alive: alive)
        expect(r.backend.target == "w1:p34", "sesi aktif ditutup -> sesi berikutnya")
        dead = []
        var fixed = c
        fixed.follow = .fixed
        r = PMRouter.resolve(fixed, origin: nil, pick: nil, sessions: [widget], alive: alive)
        expect(r.source == .fixed && r.backend.target == "w1:p2E", "follow fixed -> terminal.target")
        r = PMRouter.resolve(fixed, origin: o, pick: nil, sessions: [widget], alive: alive)
        expect(r.source == .origin && r.backend.target == "w1:p40", "follow fixed -> jawaban tetap ke pane asal")
        fixed.target = ""
        r = PMRouter.resolve(fixed, origin: nil, pick: nil, sessions: [widget], alive: alive)
        expect(r.source == .active, "follow fixed tanpa target -> sesi aktif")
        r = PMRouter.resolve(c, origin: PaneOrigin(pane: "%3", backend: .tmux), pick: nil, sessions: [], alive: alive)
        expect(r.backend.kind == .tmux && r.backend.target == "%3", "pane asal tmux -> backend tmux")

        // Pemilik tugas: teks yang membawa #id kembali ke pane yang terakhir mengerjakan tugas itu.
        let bug = PaneOrigin(pane: "w1:p32", tab: "bug")
        var pinned = c
        pinned.follow = .fixed
        pinned.target = "w1:p34"
        var empty: Set<String> = []
        let claude: (BackendKind, String) -> Bool? = { _, p in !empty.contains(p) && !dead.contains(p) }
        r = PMRouter.resolve(pinned, origin: nil, pick: "w1:p40", sessions: [widget, audit], owner: bug, claude: claude, alive: alive)
        expect(r.source == .owner && r.backend.target == "w1:p32" && r.shortLabel == "→ bug" && r.isSession,
               "tugas milik bug -> bug, mengalahkan follow fixed dan sesi yang dipilih")
        r = PMRouter.resolve(c, origin: o, pick: nil, sessions: [widget, audit], owner: bug, claude: claude, alive: alive)
        expect(r.source == .owner && r.backend.target == "w1:p32", "balasan popup tentang tugas -> pemilik, bukan pane asal")
        empty = ["w1:p32"]
        r = PMRouter.resolve(pinned, origin: nil, pick: nil, sessions: [widget, audit], owner: bug, claude: claude, alive: alive)
        expect(r.source == .fixed && r.backend.target == "w1:p34" && (r.note ?? "").contains("bug"),
               "pemilik tanpa sesi Claude -> aturan biasa + catatan")
        r = PMRouter.resolve(c, origin: o, pick: nil, sessions: [widget, audit], owner: bug, claude: claude, alive: alive)
        expect(r.source == .origin && r.backend.target == "w1:p40" && (r.note ?? "").contains("bug"), "pemilik mati -> pane asal balasan")
        r = PMRouter.resolve(c, origin: bug, pick: nil, sessions: [widget, audit], owner: bug, claude: claude, alive: alive)
        expect(r.source == .active && r.backend.target == "w1:p34", "pane asal = pemilik mati -> sesi aktif")
        empty = []
        r = PMRouter.resolve(pinned, origin: nil, pick: nil, sessions: [widget], owner: nil, claude: claude, alive: alive)
        expect(r.source == .fixed && r.backend.target == "w1:p34", "tanpa tugas -> aturan sekarang")

        // Pemilik mati -> PM repo tugas (herdr "<ws>/pm", sesi dengan cwd repo, repos[].pm untuk tmux).
        var rc = pinned
        rc.repos = [RepoRef(owner: "o", name: "tickethub-app", label: "app"),
                    RepoRef(owner: "o", name: "tickethub-stack", label: "stack", path: "/tmp/dw-stack")]
        rc.defaultRepo = "tickethub-app"
        let stackRepo = rc.repo("stack")!, appRepo = rc.repo("app")!
        let stackPM = PaneOrigin(pane: "wY:p1", backend: .herdr, tab: "stack/pm")
        empty = ["w1:p32"]
        r = PMRouter.resolve(rc, origin: nil, pick: nil, sessions: [widget], owner: bug, repo: stackRepo,
                             herdrPMs: ["stack": stackPM], claude: claude, alive: alive)
        expect(r.source == .repo && r.backend.target == "wY:p1" && (r.note ?? "").contains("PM stack (stack/pm)"),
               "pemilik mati -> PM repo (stack/pm) + catatan")
        let cwdPM = PMSession(pane: "%5", backend: .tmux, tab: "pm:0.1", cwd: "/tmp/dw-stack/worktree/x")
        r = PMRouter.resolve(rc, origin: nil, pick: nil, sessions: [widget, cwdPM], owner: bug, repo: stackRepo,
                             herdrPMs: nil, claude: claude, alive: alive)
        expect(r.source == .repo && r.backend.kind == .tmux && r.backend.target == "%5", "PM repo dari cwd sesi (tanpa herdr)")
        var tm = rc
        tm.backend = .tmux
        tm.target = "pm:0.0"
        tm.repos[1] = RepoRef(owner: "o", name: "tickethub-stack", label: "stack", pm: "pm:0.1")
        r = PMRouter.resolve(tm, origin: nil, pick: nil, sessions: [], owner: PaneOrigin(pane: "%9", backend: .tmux),
                             repo: tm.repo("stack"), claude: { _, p in p == "%9" ? false : nil }, alive: { _, _ in nil })
        expect(r.source == .repo && r.backend.kind == .tmux && r.backend.target == "pm:0.1", "tmux: repos[].pm")
        // Target mati: tidak pernah dikirim ke sana.
        dead = ["w1:p34"]
        r = PMRouter.resolve(rc, origin: nil, pick: nil, sessions: [audit], owner: nil, claude: claude, alive: alive)
        expect(r.source == .active && r.backend.target == "w1:p40" && (r.note ?? "").contains("w1:p34"),
               "target mati (follow fixed) -> sesi PM hidup, bukan target")
        r = PMRouter.resolve(rc, origin: nil, pick: nil, sessions: [], owner: nil,
                             herdrPMs: ["app": PaneOrigin(pane: "wZ:p1", backend: .herdr, tab: "app/pm")], claude: claude, alive: alive)
        expect(r.source == .repo && r.backend.target == "wZ:p1" && r.shortLabel == "→ app/pm", "target mati, tanpa sesi -> PM repo default")
        r = PMRouter.resolve(rc, origin: nil, pick: nil, sessions: [], owner: bug, repo: stackRepo, claude: claude, alive: alive)
        expect(r.source == .none && !r.isSession && r.backend.send("x", dryRun: true)?.contains("repo stack") == true,
               "target mati, tanpa PM hidup -> gagal dengan pesan jelas")
        _ = appRepo
        dead = []
        var term = rc
        term.backend = .terminal
        term.target = "1:2"
        r = PMRouter.resolve(term, origin: nil, pick: nil, sessions: [], owner: bug, repo: stackRepo,
                             claude: { _, _ in false }, alive: { _, _ in nil })
        expect(r.source == .fixed && r.backend.kind == .terminal && r.backend.send("x", dryRun: true) == nil,
               "Terminal/iTerm: tidak bisa cek pane -> tetap ke terminal.target")
        empty = []
        // Tab "pm" workspace repo = sesi PM; tab programmer tidak.
        let tabRules = PMRules()
        expect(tabRules.accepts(["pane": "wY:p1", "backend": "herdr", "workspace": "stack", "tab": "pm"]), "tab pm di workspace stack dihitung")
        expect(!tabRules.accepts(["pane": "wY:p2", "backend": "herdr", "workspace": "stack", "tab": "prog-1"]), "tab prog-1 tidak dihitung")
        let pmp = PMRouter.pmPanes([["pane_id": "wY:p1", "tab_id": "wY:t1", "workspace_id": "wY", "label": "stack/pm", "agent": "claude"],
                                    ["pane_id": "wY:p2", "tab_id": "wY:t2", "workspace_id": "wY", "label": "stack/prog-1", "agent": "claude"],
                                    ["pane_id": "wZ:p1", "tab_id": "wZ:t1", "workspace_id": "wZ", "label": "app/pm", "agent": NSNull()]],
                                   tabs: ["wY:t1": "pm", "wY:t2": "prog-1", "wZ:t1": "pm"], workspaces: ["wY": "stack", "wZ": "app"], rules: tabRules)
        expect(pmp.keys.sorted() == ["stack"] && pmp["stack"]?.pane == "wY:p1", "herdr: pane <ws>/pm berisi Claude")
        expect(RepoPM.repo(of: ["id": "81", "task": "cache Agoda (#760)"], rc)?.label == "app"
               && RepoPM.repo(of: ["pr": "stack#12"], rc)?.label == "stack" && RepoPM.repo(of: ["task": "x"], rc) == nil,
               "repo tugas dari pr / teks (#760 = repo default)")

        // Pemilik dibaca dari file tugas: "owner", kalau tidak ada entri history terbaru yang membawa pane.
        let owners = TaskOwners.parse(Data(#"{"items":[{"id":"73","owner":{"pane":"w1:p32","paneBackend":"herdr","tab":"bug"},"history":[{"pane":"w1:p35","tab":"audit"}]},{"id":74,"history":[{"pane":"w1:p35","tab":"audit"},{"pane":"w1:p2","tab":"mobile"},{"kind":"x"}]},{"id":"75"}]}"#.utf8))
        expect(owners["73"] == bug && owners["74"]?.pane == "w1:p2" && owners["75"] == nil, "pemilik dari owner / history")

        // Pane asal dari record JSON
        expect(PaneOrigin(["pane": "w1:p34", "tab": "widget"]) == PaneOrigin(pane: "w1:p34", backend: .herdr, tab: "widget"), "PaneOrigin dari event")
        expect(PaneOrigin(["title": "x"]) == nil, "tanpa pane -> nil")
        let e = PromptHistoryEntry(date: Date(), item: nil, text: "x", status: "terkirim", pane: "w1:p40", paneBackend: "herdr", tab: "audit")
        expect(e.origin?.pane == "w1:p40", "riwayat prompt menyimpan pane tujuan")

        // Popup hook per pane
        let now = Date()
        let at = ISO8601DateFormatter().string(from: now)
        let evA: [String: Any] = ["id": "a", "at": at, "type": "permission_prompt", "message": "Claude needs your permission", "pane": "w1:p34", "tab": "widget"]
        let evB: [String: Any] = ["id": "b", "at": at, "type": "permission_prompt", "message": "Claude needs your permission to use Edit", "pane": "w1:p40", "tab": "audit"]
        let anyPM = PMRules()          // tanpa pm.cwd: aturan config pengguna tidak ikut menentukan hasil uji
        var h = PMDialogWatcher.pickHook([evA, evB], mode: "auto", canRead: false, canSendKeys: true, watchedPane: nil, now: now, rules: anyPM)
        expect(h.dialog?.hookID == "b" && h.dialog?.origin?.pane == "w1:p40" && h.others == 1, "dua sesi -> popup terbaru + 1 menunggu, tidak dicampur")
        h = PMDialogWatcher.pickHook([evA, evB], mode: "auto", canRead: true, canSendKeys: true, watchedPane: "w1:p40", now: now, rules: anyPM)
        expect(h.dialog?.hookID == "a" && h.others == 0, "layar sesi aktif dibaca -> hook hanya untuk pane lain")
        h = PMDialogWatcher.pickHook([["id": "c", "at": at, "type": "permission_prompt", "message": "x"]], mode: "auto", canRead: true,
                                     canSendKeys: true, watchedPane: "w1:p40", now: now, rules: anyPM)
        expect(h.dialog == nil, "event lama tanpa pane + layar dibaca -> tidak dobel")
        h = PMDialogWatcher.pickHook([evA], mode: "off", canRead: false, canSendKeys: true, watchedPane: nil, now: now, rules: anyPM)
        expect(h.dialog == nil, "hookPopups off -> tidak ada popup")

        // Hanya izin yang jadi popup: idle_prompt / notifikasi lain tidak (juga event lama yang masih di file).
        let idle: [String: Any] = ["id": "i", "at": at, "type": "idle_prompt", "message": "Claude is waiting for your input", "pane": "w1:p41"]
        h = PMDialogWatcher.pickHook([evA, idle], mode: "always", canRead: false, canSendKeys: true, watchedPane: nil, now: now, rules: anyPM)
        expect(h.dialog?.hookID == "a" && h.others == 0, "idle_prompt -> tanpa popup, izin tetap tampil")
        expect(PMDialogWatcher.dialog(fromHook: idle, canSendKeys: true, now: now) == nil
               && PMDialogWatcher.dialog(fromHook: ["id": "e", "at": at, "type": "elicitation_dialog", "message": "permission?"], canSendKeys: true, now: now) == nil
               && PMDialogWatcher.dialog(fromHook: ["id": "l", "at": at, "message": "Claude needs your permission"], canSendKeys: true, now: now)?.kind == .permission,
               "hanya permission_prompt (event lama tanpa type: kata permission)")

        // Aturan sesi PM: cwd persis pm.cwd + workspace pm.workspaces (default ["pm"]).
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dw-pmrules-\(UUID().uuidString)")
        let wt = home.appendingPathComponent("tickethub/worktree/app/fix")
        try? FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let rules = PMRules(pm: ["cwd": home.path])           // string, bukan daftar
        expect(rules.workspaces == ["pm"], "pm.workspaces default [\"pm\"]")
        expect(rules.accepts(["cwd": home.path + "/", "workspace": "pm"]), "cwd sama persis (garis miring akhir diabaikan) -> sesi PM")
        expect(rules.accepts(["cwd": wt.path, "workspace": "pm"]), "workspace pm -> sesi PM walau sedang cd ke worktree")
        expect(!rules.accepts(["cwd": wt.path]), "workspace tak diketahui + cwd di bawah pm.cwd -> bukan sesi PM")
        expect(!rules.accepts(["cwd": home.path, "workspace": "stack"]), "workspace stack -> bukan sesi PM walau cwd sama")
        expect(!rules.accepts(["cwd": wt.path, "workspace": "stack", "role": "pm"]), "role pm tidak membuka workspace lain")
        expect(rules.accepts(["cwd": wt.path, "workspace": "pm", "role": "pm"]), "role pm (DESKWIDGETS_ROLE) -> sesi PM")
        expect(!rules.accepts([:]), "tanpa workspace dan cwd saat pm.cwd diatur -> dibuang")
        expect(PMRules(pm: ["cwd": [home.path], "workspaces": [String]()]).accepts(["cwd": home.path, "workspace": "bot"]),
               "pm.workspaces [] -> semua workspace")
        expect(PMRules(pm: ["cwd": [home.path], "workspaces": ["Stack"]]).accepts(["cwd": home.path, "workspace": "stack"]),
               "nama workspace tanpa beda huruf besar-kecil")
        let agentEv: [String: Any] = ["id": "g", "at": at, "type": "permission_prompt", "message": "Claude needs your permission", "pane": "wA:p1",
                                      "cwd": wt.path, "workspace": "stack"]
        h = PMDialogWatcher.pickHook([evA.merging(["cwd": home.path, "workspace": "pm"]) { $1 }, agentEv], mode: "always", canRead: false,
                                     canSendKeys: true, watchedPane: nil, now: now, rules: rules)
        expect(h.dialog?.hookID == "a" && h.others == 0, "event hook dari pane agent (workspace stack) -> tidak jadi popup")
        let dA = PMDialogWatcher.dialog(fromHook: evA, canSendKeys: false, now: now)
        expect(dA?.fallback == true && dA?.answerable == false && dA?.options.isEmpty == true,
               "popup hook sebelum layar dibaca: netral, tanpa opsi (tidak ada Enter buta)")
        expect(dA?.signature != PMDialogWatcher.dialog(fromHook: evB, canSendKeys: true, now: now)?.signature, "signature beda per pane")
        hookScreens(expect, evA: evA, evB: evB, now: now, rules: anyPM)

        // File: pm-sessions.json & hapus satu event hook
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dw-routing-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sf = tmp.appendingPathComponent("pm-sessions.json")
        try? Data(#"{"sessions":[{"pane":"w1:p34","backend":"herdr","tab":"widget","at":"2026-12-05T16:00:00+07:00"},{"pane":"x","backend":"terminal"}]}"#.utf8).write(to: sf)
        let ss = PMRouter.readSessions(sf, rules: anyPM)
        expect(ss.count == 1 && ss[0].label == "widget", "pm-sessions.json dibaca (backend tak dikenal dibuang)")
        let mixed: [String: Any] = ["sessions": [
            ["pane": "wA:p1", "backend": "herdr", "tab": "prog-1", "cwd": wt.path, "workspace": "stack"],
            ["pane": "wA:p4", "backend": "herdr", "tab": "github", "cwd": home.path, "workspace": "stack"],
            ["pane": "w1:p2", "backend": "herdr", "tab": "audit", "cwd": wt.path],
            ["pane": "w1:p1", "backend": "herdr", "tab": "pm-utama", "cwd": home.path, "workspace": "pm"],
        ]]
        try? JSONSerialization.data(withJSONObject: mixed).write(to: sf)
        expect(PMRouter.readSessions(sf, rules: rules).map(\.pane) == ["w1:p1"], "pm-sessions.json: sesi agent / workspace lain / subfolder dibuang saat dibaca")
        let hf = tmp.appendingPathComponent("pm-hook-event.json")
        var top = evB
        top["events"] = [evA, evB]
        try? JSONSerialization.data(withJSONObject: top).write(to: hf)
        expect(PMDialogWatcher.removeHookEvent("b", url: hf), "hapus event b")
        let left = (try? Data(contentsOf: hf)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        expect(left?["id"] as? String == "a" && PMDialogWatcher.hookEvents(left).count == 1, "event a tetap (level atas = terbaru)")
        expect(PMDialogWatcher.removeHookEvent("a", url: hf) && !FileManager.default.fileExists(atPath: hf.path), "event terakhir -> file dihapus")
        try? JSONSerialization.data(withJSONObject: evA).write(to: hf)
        expect(PMDialogWatcher.hookEvents((try? Data(contentsOf: hf)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }).count == 1,
               "format lama (satu event) tetap dibaca")
        print(fails == 0 ? "routing: semua lulus" : "routing: \(fails) gagal")
        return fails == 0 ? 0 : 1
    }

    @MainActor
    static func profiles() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }
        let d = UserDefaults(suiteName: "deskwidgets.selftest.\(ProcessInfo.processInfo.processIdentifier)")!
        func cfg(_ o: [String: Any]) -> ConfigValue { AppConfig.parse(o, defaults: d) }
        // Widget alat profil (default nyala) diuji di `--selftest tools`; di sini hanya daftar widget biasa.
        // Rencana Ide (default nyala, widgets.disabled) diuji di `--selftest ideas`.
        func on(_ c: ConfigValue) -> [String] {
            c.profile.available.filter { c.isEnabled($0) && !WidgetID.profileTools.contains($0) && !WidgetID.defaultOn.contains($0) }
        }

        // Profil dari config
        let devList = ["audit", "timer", "prompt", "emulator"]
        let base: [String: Any] = ["version": 2, "terminal": ["backend": "tmux"], "widgets": ["enabled": devList]]
        expect(cfg(base).profile == .developer, "tanpa profile.name -> developer")
        expect(on(cfg(base)) == devList, "developer memakai widgets.enabled lama")
        var m = base; m["profile"] = ["name": "marketing"]
        expect(cfg(m).profile == .marketing && on(cfg(m)) == ProfileKind.marketing.defaultWidgets, "marketing -> widget bawaan marketing")
        expect(!cfg(m).isEnabled("prompt") && !cfg(m).isEnabled("pmDialog") && !cfg(m).isEnabled("herdr") && !cfg(m).isEnabled("emulator"),
               "marketing: tanpa prompt / pmDialog / herdr / emulator")
        m["widgets"] = ["enabled": devList, "byProfile": ["marketing": ["kpi", "tautan", "prompt", "audit"]]]
        expect(on(cfg(m)) == ["audit", "links", "kpi"], "widgets.byProfile.marketing dihormati; prompt tetap tidak ikut")
        var back = m; back["profile"] = ["name": "developer"]
        expect(on(cfg(back)) == devList, "kembali ke developer -> widgets.enabled tidak berubah")
        var ds = base; ds["profile"] = ["name": "Desain"]
        expect(cfg(ds).profile == .design && on(cfg(ds)) == ProfileKind.design.defaultWidgets, "\"Desain\" -> design + widget bawaan")
        var bad = base; bad["profile"] = ["name": "akuntan"]
        expect(cfg(bad).profile == .developer, "profil tak dikenal -> developer")
        expect(WidgetID.title("audit", .marketing) == "Tugas" && WidgetID.title("audit", .developer) == "Audit", "judul netral \"Tugas\"")

        // Layout: setiap widget yang tersedia punya tempat, tidak tumpang-tindih, muat di 1470x900
        for p in ProfileKind.allCases {
            for k in [ThemeKind.pastel, .comic] {
                let table = Layouts.table(k, p)
                let ids = p.available.map(WidgetID.windowID).filter { $0 != "pmDialog" }
                let missing = ids.filter { id in !table.contains { $0.id == id } }
                expect(missing.isEmpty, "layout \(p.rawValue)/\(k.rawValue): lengkap \(missing)")
                guard !p.isDeveloper else { continue }
                let rects = table.map { ($0.id, NSRect(x: $0.defaultTopLeft.x, y: $0.defaultTopLeft.y, width: $0.cardSize.width, height: $0.cardSize.height)) }
                var clash: [String] = []
                for i in rects.indices { for j in rects.indices where j > i && rects[i].1.intersects(rects[j].1) { clash.append("\(rects[i].0)+\(rects[j].0)") } }
                expect(clash.isEmpty, "layout \(p.rawValue)/\(k.rawValue): tidak tumpang-tindih \(clash)")
                let far = rects.filter { $0.1.maxX > 1470 || $0.1.maxY > 900 }.map(\.0)
                expect(far.isEmpty, "layout \(p.rawValue)/\(k.rawValue): muat di 1470x900 \(far)")
            }
        }
        expect(Layouts.posKey("audit", .pastel, .developer) == "pos.audit" && Layouts.posKey("audit", .comic, .developer) == "pos.comic.audit",
               "kunci posisi developer tidak berubah")
        expect(Layouts.posKey("kpi", .anime, .marketing) == "pos.marketing.kpi" && Layouts.posKey("kpi", .comic, .design) == "pos.design.comic.kpi",
               "kunci posisi per profil + tema")

        // Data widget baru
        let links = QuickLink.parse(["links": [["id": 3, "title": "Ads", "url": "ads.google.com"], ["url": "~/Dokumen/brief.pdf"],
                                               ["title": "kosong", "url": ""], ["id": "9", "url": "mailto:a@b.co"]]])
        expect(links.count == 3 && links[0].id == "3" && links[0].target?.absoluteString == "https://ads.google.com", "links: tanpa skema -> https")
        expect(links[1].kind == .file && links[1].target?.isFileURL == true && links[1].title == "~/Dokumen/brief.pdf", "links: path -> file")
        expect(links[2].kind == .other && links[2].target?.scheme == "mailto", "links: skema lain dipertahankan")
        expect(QuickLink(id: "1", title: "", url: "localhost:3000").target?.absoluteString == "https://localhost:3000", "links: host:port")
        let kpis = KPIItem.parse(["items": [["id": "1", "label": "Leads", "target": 1000, "current": 640, "unit": "leads"],
                                            ["label": "CTR", "target": "2,5", "current": "3"], ["target": 5]]])
        expect(kpis.count == 2 && kpis[0].percentText == "64%" && !kpis[0].done && kpis[1].done && kpis[1].id == "2", "kpi: persen + tercapai")
        let nums: [(String, Double?)] = [("1.000", 1000), ("1.000,5", 1000.5), ("1,5", 1.5), ("1.5", 1.5), ("1.250.000", 1_250_000),
                                         ("12rb", 12000), ("1,2jt", 1_200_000), ("0.125", 0.125), ("abc", nil), ("", nil)]
        expect(nums.allSatisfy { KPIItem.parseNumber($0.0) == $0.1 }, "kpi: angka gaya Indonesia \(nums.filter { KPIItem.parseNumber($0.0) != $0.1 }.map(\.0))")
        expect(HexColor.normalize("#abc") == "#AABBCC" && HexColor.normalize("ff8fb8") == "#FF8FB8" && HexColor.normalize("#12345") == nil
               && HexColor.normalize("zzzzzz") == nil, "palet: normalisasi hex")
        let pals = ColorPalette.parse(["palettes": [["id": "1", "name": "Brand", "colors": ["#ff8fb8", "bukan", "5B4A6B"]], ["colors": []]]])
        expect(pals.count == 2 && pals[0].colors == ["#FF8FB8", "#5B4A6B"] && pals[1].name == "Palet 2", "palet: parse")

        // Tugas mode manual + file JSON atomik, di folder sementara
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deskwidgets-selftest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let audit = tmp.appendingPathComponent("audit.json")
        func items() -> [[String: Any]] { DataFile.read(audit)?["items"] as? [[String: Any]] ?? [] }
        expect(ManualTasks.add(url: audit, task: "  Brief kampanye  ", priority: "Tinggi") == "1" && ManualTasks.add(url: audit, task: "Banner") == "2"
               && ManualTasks.add(url: audit, task: "   ") == nil, "tugas manual: tambah (audit.json dibuat, id berurut, kosong ditolak)")
        expect(DataFile.read(audit)?["title"] as? String == "Tugas" && items().first?["task"] as? String == "Brief kampanye"
               && items().first?["status"] as? String == "belum" && CalendarBridge.parseDate(items().first?["createdAt"]) != nil,
               "tugas manual: field seperti deskctl audit add")
        expect(ManualTasks.setStatus(url: audit, id: "1", status: "berjalan") && items()[0]["startedAt"] != nil
               && (items()[0]["history"] as? [[String: Any]])?.last?["kind"] as? String == "mulai", "tugas manual: berjalan -> startedAt + history mulai")
        expect(ManualTasks.setStatus(url: audit, id: "1", status: "selesai") && items()[0]["finishedAt"] != nil, "tugas manual: selesai -> finishedAt")
        expect(ManualTasks.setStatus(url: audit, id: "1", status: "belum") && items()[0]["startedAt"] == nil && items()[0]["finishedAt"] == nil
               && (items()[0]["history"] as? [[String: Any]])?.count == 3, "tugas manual: belum -> waktu dihapus, history tetap")
        expect(!ManualTasks.setStatus(url: audit, id: "1", status: "review") && !ManualTasks.setStatus(url: audit, id: "77", status: "selesai"),
               "tugas manual: status / id tak dikenal ditolak")
        expect(ManualTasks.next("belum") == "berjalan" && ManualTasks.next("berjalan") == "selesai" && ManualTasks.next("selesai") == "belum"
               && ManualTasks.next("hold") == "berjalan", "tugas manual: urutan klik status")
        expect(ManualTasks.remove(url: audit, id: "1") && items().count == 1 && items()[0]["id"] as? String == "2"
               && ManualTasks.add(url: audit, task: "Baru") == "3", "tugas manual: hapus, id tidak dipakai ulang")
        try? "{rusak".write(to: audit, atomically: true, encoding: .utf8)
        expect(ManualTasks.add(url: audit, task: "x") == nil && (try? String(contentsOf: audit, encoding: .utf8)) == "{rusak",
               "file rusak tidak ditimpa")
        let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []).filter { $0 != "audit.json" && $0 != ".deskctl.lock" }
        expect(leftovers.isEmpty, "tulis atomik: tidak ada file sementara tertinggal \(leftovers)")
        print(fails == 0 ? "profiles: semua lulus" : "profiles: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }

    /// `--selftest promptchips`: PromptChipGroups (aturan sama dengan web/chip-groups.js, diuji di tests/test_prompt_chips.py).
    static func promptChips() -> Int32 {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jakarta")!
        let iso = ISO8601DateFormatter()
        func item(_ id: String, _ created: String?, started: String? = nil) -> AuditItem {
            AuditItem(id: id, area: "", task: "t\(id)", scale: "", priority: "", status: "belum",
                      startedAt: started.flatMap { iso.date(from: $0) }, createdAt: created.flatMap { iso.date(from: $0) })
        }
        let now = iso.date(from: "2026-12-11T09:00:00+07:00")!
        let items = [
            item("1", "2025-12-09T10:00:00+07:00"),
            item("2", "2026-12-09T08:00:00+07:00"),
            item("3", "2026-12-09T15:00:00+07:00"),
            item("4", nil),
            item("5", "2026-12-10T23:59:00+07:00"),
            item("6", "2026-12-11T00:01:00+07:00"),
            item("7", nil, started: "2026-12-11T08:00:00+07:00"),
            item("10", nil),
            item("9", "2026-12-10T16:00:00Z"),   // = 10 Des 23:00 WIB → Kemarin, sebelum #5 (23:59)
        ]
        let g = PromptChipGroups.groups(items, now: now, calendar: cal)
        let got = g.map { "\($0.label):\($0.items.map(\.id).joined(separator: ","))" }.joined(separator: " | ")
        let want = "Hari ini:7,6 | Kemarin:5,9 | 9 Des:3,2 | 9 Des 2025:1 | Lainnya:10,4"
        let keys = g.map(\.id).joined(separator: ",")
        let wantKeys = "2026-12-11,2026-12-10,2026-12-09,2025-12-09,"
        var ok = got == want && keys == wantKeys
        ok = ok && PromptChipGroups.groups([], now: now, calendar: cal).isEmpty
        print("promptchips: \(got)")
        print("keys       : \(keys)")
        print(ok ? "OK" : "GAGAL (harap: \(want) / \(wantKeys))")
        return ok ? 0 : 1
    }
}
