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
            print("widgets   : \(WidgetID.all.filter(c.isEnabled).joined(separator: ","))")
            print("prefix    : \(PromptStore.prefix(item: "7")) | \(PromptStore.prefix(item: nil))")
            print("templates : \(c.templates.map { "\($0.label)=\($0.text)" }.joined(separator: " | "))")
            print("calendar  : \(c.calendarName)")
            print("wallpaper : \(c.wallpaperDir ?? "(tidak diganti)")")
            print("tema      : \(c.themeName ?? "(bawaan)")")
            print("emulator  : adb=\(c.adbPath.isEmpty ? "(auto)" : c.adbPath) device=\(c.emulatorDevice.isEmpty ? "(auto)" : c.emulatorDevice)")
            print("default   : \(c.defaultRepo)")
            for r in c.repos { print("repo      : \(r.owner)/\(r.name) label=\(r.label)") }
            print("message   : \(PromptStore.message(item: "7", text: "halo\nbaris 2", images: ["/tmp/a b.png"]).debugDescription)")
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
        default:
            print("selftest tidak dikenal: \(cmd)"); return 2
        }
        return 0
    }
}
