import Foundation

// MARK: - Backend terminal (config.json → terminal.backend)
//
// Satu protokol untuk semua cara berbicara dengan sesi PM (Claude Code) di terminal:
// - herdr    : `herdr agent prompt/get`, `herdr pane read/send-keys/send-text` (target = pane "w1:p2" atau nama agent)
// - tmux     : `tmux load-buffer` + `paste-buffer -p` (bracketed paste, aman untuk teks multiline) + `send-keys Enter`,
//              `capture-pane` untuk membaca layar (target = "session:window.pane")
// - terminal : Terminal.app / iTerm2 lewat AppleScript (`do script` / `write text`); target = "" (tab depan),
//              "<jendela>:<tab>" atau tty "/dev/ttys003". Layar tidak dibaca: balasan PM datang lewat
//              `deskctl reply` / `deskctl notify`, popup izin lewat hook Claude Code (`deskctl hook`).
// Semua perintah dijalankan sebagai Process dengan argumen terpisah (tanpa shell), teks lewat stdin/argv,
// jadi kutip, `$`, backtick, dan baris baru tidak perlu di-escape.

enum TermKey: String, Sendable { case up, down, enter, esc }

enum ReadMode: Sendable, Equatable {
    case visibleANSI       // layar terlihat dengan warna (deteksi kotak input)
    case recent            // layar + sedikit riwayat, baris tidak dipotong (balasan PM)
    case bottom(Int)       // n baris terakhir (dialog izin)
}

/// Satu perintah yang akan dijalankan (atau dicatat saat dry-run).
struct TermCommand: Equatable, Sendable, CustomStringConvertible {
    var exe: String
    var args: [String]
    var stdin: String? = nil
    var env: [String: String] = [:]
    /// Jeda setelah perintah (mis. antara paste dan Enter).
    var delay: TimeInterval = 0

    var description: String {
        let q: (String) -> String = { s in
            s.range(of: #"^[A-Za-z0-9_./:=@%+-]+$"#, options: .regularExpression) != nil ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        var line = (env.sorted { $0.key < $1.key }.map { "\($0.key)=\(q($0.value))" } + [q(exe)] + args.map(q)).joined(separator: " ")
        if let stdin { line += " <<< " + q(stdin) }
        return line
    }
}

struct RunResult: Sendable { var status: Int32; var stdout: String; var stderr: String }

enum ProcRunner {
    static func run(_ c: TermCommand, timeout: TimeInterval) -> RunResult {
        let p = Process()
        if c.exe.contains("/") {
            p.executableURL = URL(fileURLWithPath: c.exe)
            p.arguments = c.args
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = [c.exe] + c.args
        }
        var env = ProcessInfo.processInfo.environment
        // App dari Finder/launchd punya PATH minim.
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for (k, v) in c.env { env[k] = v }
        p.environment = env
        let out = Pipe(), err = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = c.stdin == nil ? FileHandle.nullDevice : inp
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch {
            return RunResult(status: -1, stdout: "", stderr: "\((c.exe as NSString).lastPathComponent) tidak bisa dijalankan: \(error.localizedDescription)")
        }
        if let s = c.stdin {
            let h = inp.fileHandleForWriting
            DispatchQueue.global().async { h.write(Data(s.utf8)); try? h.close() }
        }
        // Baca pipa di thread lain supaya output besar tidak membuat proses macet.
        var outData = Data(), errData = Data()
        let readers = DispatchGroup()
        DispatchQueue.global().async(group: readers) { outData = out.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: readers) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = readers.wait(timeout: .now() + 1)
            return RunResult(status: -2, stdout: "", stderr: "\((c.exe as NSString).lastPathComponent) tidak merespons (\(Int(timeout)) dtk)")
        }
        _ = readers.wait(timeout: .now() + 2)
        return RunResult(status: p.terminationStatus,
                         stdout: String(decoding: outData, as: UTF8.self),
                         stderr: String(decoding: errData, as: UTF8.self))
    }

    /// Pesan error singkat. herdr menulis error sebagai JSON {"error":{"code","message"}}.
    static func errorMessage(_ r: RunResult, tool: String) -> String {
        for s in [r.stderr, r.stdout] {
            if let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any],
               let e = obj["error"] as? [String: Any] {
                let msg = e["message"] as? String ?? ""
                let code = e["code"] as? String ?? ""
                return msg.isEmpty ? code : (code.isEmpty ? msg : "\(msg) (\(code))")
            }
        }
        let raw = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "\(tool) gagal (exit \(r.status))" : String(raw.prefix(200))
    }
}

protocol TerminalBackend: Sendable {
    var kind: BackendKind { get }
    var target: String { get }
    /// Layar sesi PM bisa dibaca (deteksi kotak input, balasan PM, dialog izin dari layar).
    var canRead: Bool { get }
    /// Bisa mengirim tombol (panah/Enter/Esc) dan teks tanpa Enter — untuk menjawab dialog dari popup.
    var canSendKeys: Bool { get }
    /// Label singkat untuk UI, mis. "herdr w1:p2", "tmux pm:0.0", "Terminal 1:2".
    var label: String { get }
    /// nil = siap; selain itu alasan tidak bisa dipakai (mis. target belum diatur).
    func problem() -> String?

    func sendCommands(_ text: String) -> [TermCommand]
    func keyCommands(_ keys: [TermKey]) -> [TermCommand]
    func literalCommands(_ text: String) -> [TermCommand]
    func readCommand(_ mode: ReadMode) -> TermCommand?
    func focusCommands() -> [TermCommand]
    /// Status agent (working | idle | blocked | done | unknown); nil = backend tidak tahu.
    func status() -> Result<String, BackendError>
    /// Hasil baca mentah → teks layar (mis. herdr: agent → pane).
    func read(_ mode: ReadMode) -> Result<String, BackendError>
}

struct BackendError: Error, Equatable, Sendable { let message: String }

extension TerminalBackend {
    var toolName: String { kind == .terminal ? "osascript" : kind.rawValue }

    func execute(_ cmds: [TermCommand], dryRun: Bool, timeout: TimeInterval = 20) -> String? {
        if let p = problem() { return p }
        for c in cmds {
            if dryRun {
                BackendLog.dryRun(c)
            } else {
                let r = ProcRunner.run(c, timeout: timeout)
                if r.status != 0 { return ProcRunner.errorMessage(r, tool: toolName) }
            }
            if c.delay > 0 { Thread.sleep(forTimeInterval: c.delay) }
        }
        return nil
    }

    /// Kirim teks lalu submit (Enter). nil = berhasil.
    func send(_ text: String, dryRun: Bool) -> String? { execute(sendCommands(text), dryRun: dryRun) }
    func sendKeys(_ keys: [TermKey], dryRun: Bool) -> String? {
        guard canSendKeys else { return "Backend \(kind.rawValue) tidak bisa mengirim tombol; jawab di terminal." }
        return execute(keyCommands(keys), dryRun: dryRun, timeout: 5)
    }
    func sendLiteral(_ text: String, dryRun: Bool) -> String? {
        guard canSendKeys else { return "Backend \(kind.rawValue) tidak bisa mengetik tanpa Enter; jawab di terminal." }
        return execute(literalCommands(text), dryRun: dryRun, timeout: 5)
    }
    func focus() -> String? { execute(focusCommands(), dryRun: false, timeout: 8) }

    func read(_ mode: ReadMode) -> Result<String, BackendError> {
        if let p = problem() { return .failure(BackendError(message: p)) }
        guard let c = readCommand(mode) else { return .failure(BackendError(message: "backend \(kind.rawValue) tidak membaca layar")) }
        let r = ProcRunner.run(c, timeout: 5)
        return r.status == 0 ? .success(r.stdout) : .failure(BackendError(message: ProcRunner.errorMessage(r, tool: toolName)))
    }
}

enum BackendLog {
    static var dryRunURL: URL { AppPaths.support.appendingPathComponent("prompt-dryrun.log") }
    static func dryRun(_ c: TermCommand) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(c)\n"
        if let h = try? FileHandle(forWritingTo: dryRunURL) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(to: dryRunURL, atomically: true, encoding: .utf8)
        }
        DebugLog.write("backend dry-run: \(line.trimmingCharacters(in: .newlines))")
    }
}

enum Backends {
    /// Backend sesuai config saat ini (dibuat ulang tiap panggilan; murah).
    static func current(_ c: ConfigValue = AppConfig.shared.value) -> TerminalBackend {
        switch c.backend {
        case .herdr: return HerdrBackend(target: c.target, exe: c.herdrPath, socket: c.herdrSocket)
        case .tmux: return TmuxBackend(target: c.target, exe: c.tmuxPath, app: c.terminalApp)
        case .terminal: return AppleTerminalBackend(target: c.target, app: c.terminalApp)
        }
    }

    /// Bungkus teks multiline dengan bracketed paste supaya baris baru tidak langsung men-submit di Claude Code.
    static func pasteWrapped(_ text: String) -> String {
        text.contains("\n") ? "\u{1B}[200~" + text + "\u{1B}[201~" : text
    }
}

// MARK: - herdr

struct HerdrBackend: TerminalBackend {
    let target: String
    let exe: String
    let socket: String
    var kind: BackendKind { .herdr }
    var canRead: Bool { true }
    var canSendKeys: Bool { true }
    var label: String { "herdr \(target)" }

    func problem() -> String? {
        if target.isEmpty { return "Target PM belum diatur: deskctl config set-backend herdr <pane|agent>" }
        if !FileManager.default.isExecutableFile(atPath: exe) { return "herdr tidak ditemukan di \(exe) (atur terminal.herdrPath)" }
        return nil
    }

    private func cmd(_ args: [String]) -> TermCommand {
        TermCommand(exe: exe, args: args, env: ["HERDR_SOCKET_PATH": socket])
    }
    var isPaneID: Bool { target.range(of: #"^w[0-9A-Za-z]+:p[0-9A-Za-z]+$"#, options: .regularExpression) != nil }

    func sendCommands(_ text: String) -> [TermCommand] { [cmd(["agent", "prompt", target, text])] }
    func keyCommands(_ keys: [TermKey]) -> [TermCommand] {
        keys.map { var c = cmd(["pane", "send-keys", target, $0.rawValue]); c.delay = 0.15; return c }
    }
    func literalCommands(_ text: String) -> [TermCommand] { [cmd(["pane", "send-text", target, text])] }
    func focusCommands() -> [TermCommand] { [cmd(["agent", "focus", target])] }

    func readCommand(_ mode: ReadMode) -> TermCommand? {
        switch mode {
        case .visibleANSI: return cmd(["pane", "read", target, "--source", "visible", "--format", "ansi"])
        case .recent: return cmd(["pane", "read", target, "--source", "recent-unwrapped"])
        case .bottom(let n): return cmd(["pane", "read", target, "--lines", String(n)])
        }
    }

    func agentInfo() -> Result<[String: Any], BackendError> {
        if let p = problem() { return .failure(BackendError(message: p)) }
        let r = ProcRunner.run(cmd(["agent", "get", target]), timeout: 5)
        guard r.status == 0,
              let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any],
              let agent = (obj["result"] as? [String: Any])?["agent"] as? [String: Any]
        else { return .failure(BackendError(message: ProcRunner.errorMessage(r, tool: "herdr"))) }
        return .success(agent)
    }

    func status() -> Result<String, BackendError> {
        agentInfo().map { $0["agent_status"] as? String ?? "unknown" }
    }

    func read(_ mode: ReadMode) -> Result<String, BackendError> {
        if let p = problem() { return .failure(BackendError(message: p)) }
        var c = readCommand(mode)!
        // `--source visible` butuh id pane; target berupa nama agent → cari pane-nya.
        if mode == .visibleANSI && !isPaneID {
            switch agentInfo() {
            case .success(let a):
                guard let pane = a["pane_id"] as? String else { return .failure(BackendError(message: "pane agent tidak diketahui")) }
                c.args[2] = pane
            case .failure(let e): return .failure(e)
            }
        }
        let r = ProcRunner.run(c, timeout: 5)
        return r.status == 0 ? .success(r.stdout) : .failure(BackendError(message: ProcRunner.errorMessage(r, tool: "herdr")))
    }
}

// MARK: - tmux

struct TmuxBackend: TerminalBackend {
    let target: String
    let exe: String
    let app: String
    var kind: BackendKind { .tmux }
    var canRead: Bool { true }
    var canSendKeys: Bool { true }
    var label: String { "tmux \(target)" }

    func problem() -> String? {
        if target.isEmpty { return "Target PM belum diatur: deskctl config set-backend tmux <session:window.pane>" }
        if exe.contains("/") && !FileManager.default.isExecutableFile(atPath: exe) { return "tmux tidak ditemukan di \(exe) (atur terminal.tmuxPath)" }
        return nil
    }

    private func cmd(_ args: [String], stdin: String? = nil, delay: TimeInterval = 0) -> TermCommand {
        TermCommand(exe: exe, args: args, stdin: stdin, delay: delay)
    }
    private var buffer: String { "deskwidgets-\(ProcessInfo.processInfo.processIdentifier)" }

    func sendCommands(_ text: String) -> [TermCommand] {
        // Teks lewat stdin → buffer tmux → paste (bracketed, -p) → Enter terpisah.
        [cmd(["load-buffer", "-b", buffer, "-"], stdin: text),
         cmd(["paste-buffer", "-p", "-d", "-b", buffer, "-t", target], delay: 0.25),
         cmd(["send-keys", "-t", target, "Enter"])]
    }
    func keyCommands(_ keys: [TermKey]) -> [TermCommand] {
        let names: [TermKey: String] = [.up: "Up", .down: "Down", .enter: "Enter", .esc: "Escape"]
        return keys.map { cmd(["send-keys", "-t", target, names[$0]!], delay: 0.15) }
    }
    func literalCommands(_ text: String) -> [TermCommand] { [cmd(["send-keys", "-t", target, "-l", "--", text])] }
    func focusCommands() -> [TermCommand] {
        var c = [cmd(["select-window", "-t", target]), cmd(["select-pane", "-t", target])]
        if !app.isEmpty { c.append(TermCommand(exe: "/usr/bin/open", args: ["-a", app])) }
        return c
    }
    func readCommand(_ mode: ReadMode) -> TermCommand? {
        switch mode {
        case .visibleANSI: return cmd(["capture-pane", "-p", "-e", "-J", "-t", target])
        case .recent: return cmd(["capture-pane", "-p", "-J", "-S", "-120", "-t", target])
        case .bottom: return cmd(["capture-pane", "-p", "-J", "-t", target])
        }
    }

    /// tmux tidak tahu status agent: ditebak dari layar (dialog = blocked, spinner aktif = working).
    func status() -> Result<String, BackendError> {
        read(.bottom(40)).map { Self.guessStatus($0) }
    }

    static func guessStatus(_ screen: String) -> String {
        if PMDialogParser.parse(screen) != nil { return "blocked" }
        let lines = screen.components(separatedBy: "\n").suffix(40)
        if lines.contains(where: { $0.contains("esc to interrupt") || PMReplyParser.isActiveSpinner($0) }) { return "working" }
        return "idle"
    }
}

// MARK: - Terminal.app / iTerm2 (AppleScript)

struct AppleTerminalBackend: TerminalBackend {
    let target: String
    let app: String
    var kind: BackendKind { .terminal }
    var canRead: Bool { false }
    var isITerm: Bool { app.lowercased().hasPrefix("iterm") }
    /// Terminal.app `do script` selalu menambah Enter → tidak bisa mengirim panah/Esc. iTerm2 bisa (`newline NO`).
    var canSendKeys: Bool { isITerm }
    var label: String { "\(isITerm ? "iTerm2" : "Terminal") \(target.isEmpty ? "tab depan" : target)" }

    func problem() -> String? { nil }

    /// Cari tab/sesi: "" = depan, "/dev/ttysNNN" = tty, "J:T" = jendela J tab T (mulai 1).
    static let terminalFind = """
    on findTab(spec)
        tell application "Terminal"
            if spec is "" then return selected tab of front window
            if spec starts with "/dev/" then
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of t is spec then return t
                    end repeat
                end repeat
                error "Tab Terminal dengan tty " & spec & " tidak ditemukan"
            end if
            set AppleScript's text item delimiters to ":"
            set parts to text items of spec
            set AppleScript's text item delimiters to ""
            set w to window ((item 1 of parts) as integer)
            if (count of parts) > 1 then return tab ((item 2 of parts) as integer) of w
            return selected tab of w
        end tell
    end findTab
    """

    static let itermFind = """
    on findSession(spec)
        tell application "iTerm2"
            if spec is "" then return current session of current window
            if spec starts with "/dev/" then
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is spec then return s
                        end repeat
                    end repeat
                end repeat
                error "Sesi iTerm2 dengan tty " & spec & " tidak ditemukan"
            end if
            set AppleScript's text item delimiters to ":"
            set parts to text items of spec
            set AppleScript's text item delimiters to ""
            set w to window ((item 1 of parts) as integer)
            if (count of parts) > 1 then return current session of tab ((item 2 of parts) as integer) of w
            return current session of w
        end tell
    end findSession
    """

    /// argv: 1 = target, 2 = teks, 3 = "nl" (pakai Enter) / "raw".
    var writeScript: String {
        if isITerm {
            return Self.itermFind + """

            on run argv
                set s to my findSession(item 1 of argv)
                tell application "iTerm2"
                    if item 3 of argv is "nl" then
                        tell s to write text (item 2 of argv)
                    else
                        tell s to write text (item 2 of argv) newline no
                    end if
                end tell
                return "ok"
            end run
            """
        }
        return Self.terminalFind + """

        on run argv
            set t to my findTab(item 1 of argv)
            tell application "Terminal" to do script (item 2 of argv) in t
            return "ok"
        end run
        """
    }

    var focusScript: String {
        if isITerm {
            return Self.itermFind + """

            on run argv
                set s to my findSession(item 1 of argv)
                tell application "iTerm2"
                    tell s to select
                    activate
                end tell
                return "ok"
            end run
            """
        }
        return Self.terminalFind + """

        on run argv
            set t to my findTab(item 1 of argv)
            tell application "Terminal"
                set selected of t to true
                repeat with w in windows
                    if tabs of w contains t then set index of w to 1
                end repeat
                activate
            end tell
            return "ok"
        end run
        """
    }

    private func osa(_ script: String, _ args: [String]) -> TermCommand {
        // Skrip lewat stdin ("-"), nilai lewat argv: tidak ada teks pengguna yang masuk ke kode AppleScript.
        TermCommand(exe: "/usr/bin/osascript", args: ["-"] + args, stdin: script)
    }

    func sendCommands(_ text: String) -> [TermCommand] {
        [osa(writeScript, [target, Backends.pasteWrapped(text), "nl"])]
    }
    func keyCommands(_ keys: [TermKey]) -> [TermCommand] {
        let seq: [TermKey: String] = [.up: "\u{1B}[A", .down: "\u{1B}[B", .enter: "\r", .esc: "\u{1B}"]
        return keys.map { var c = osa(writeScript, [target, seq[$0]!, "raw"]); c.delay = 0.15; return c }
    }
    func literalCommands(_ text: String) -> [TermCommand] { [osa(writeScript, [target, text, "raw"])] }
    func focusCommands() -> [TermCommand] { [osa(focusScript, [target])] }
    func readCommand(_ mode: ReadMode) -> TermCommand? { nil }
    func status() -> Result<String, BackendError> { .failure(BackendError(message: "status tidak tersedia di backend terminal")) }
}
