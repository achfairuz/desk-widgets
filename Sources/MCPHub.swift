import AppKit
import SwiftUI

// MARK: - Hub MCP (menu ikon awan → MCP)
//
// Semua perubahan lewat `deskctl mcp …` (logika, rahasia dan sinkron ke tiap AI ada di deskwidgets/mcp.py). App ini
// hanya membaca mcp.json untuk menampilkan daftar di menu. Uji: `DeskWidgets --selftest mcp [gambar.png]`.

enum DeskCtl {
    struct Output {
        let code: Int32
        let text: String
    }

    /// `deskctl` terpasang (install.sh membuat tautan di ~/.local/bin); env DESKWIDGETS_DESKCTL menggantikannya.
    static func locate(env: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                       exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        if let p = env["DESKWIDGETS_DESKCTL"], !p.isEmpty { return exists(p) ? p : nil }
        return [home + "/.local/bin/deskctl", "/opt/homebrew/bin/deskctl", "/usr/local/bin/deskctl"].first(where: exists)
    }

    /// Jalankan dan tunggu (jangan di main thread kecuali uji). `input` dikirim lewat stdin.
    static func runSync(_ args: [String], input: String? = nil, env extra: [String: String] = [:]) -> Output {
        guard let exe = locate() else { return Output(code: 127, text: "deskctl tidak ditemukan. Jalankan install.sh.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["DESKWIDGETS_HOME"] = AppPaths.support.path
        env.merge(extra) { _, new in new }
        p.environment = env
        let out = Pipe(), stdin = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = stdin
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)   // anak keluar duluan: jangan SIGPIPE
        do { try p.run() } catch { return Output(code: 126, text: error.localizedDescription) }
        try? stdin.fileHandleForWriting.write(contentsOf: Data((input ?? "").utf8))
        try? stdin.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Output(code: p.terminationStatus, text: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static let queue = DispatchQueue(label: "deskwidgets.deskctl", qos: .userInitiated)

    /// Satu per satu di luar main thread; `done` di main thread.
    static func run(_ args: [String], input: String? = nil, done: @escaping @MainActor (Output) -> Void) {
        queue.async {
            let r = runSync(args, input: input)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(r) } }
        }
    }
}

struct MCPEntry: Equatable {
    let name: String
    let type: String
    let enabled: Bool
}

enum MCPList {
    static var url: URL { AppPaths.support.appendingPathComponent("mcp.json") }

    /// nil = file ada tapi tidak valid; [] = belum ada server.
    static func read(_ url: URL = MCPList.url) -> [MCPEntry]? {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let servers = obj["servers"] as? [String: Any] else { return nil }
        return servers.keys.sorted().map { name in
            let s = servers[name] as? [String: Any] ?? [:]
            return MCPEntry(name: name, type: s["type"] as? String ?? (s["command"] != nil ? "stdio" : "http"),
                            enabled: s["enabled"] as? Bool ?? true)
        }
    }
}

// MARK: - Menu

@MainActor
final class MCPMenu: NSObject, NSMenuDelegate {
    static let shared = MCPMenu()

    static let sources = [("claude", "Claude Code"), ("codex", "Codex"), ("claude-desktop", "Claude Desktop"),
                          ("cursor", "Cursor"), ("gemini", "Gemini CLI")]

    /// Item "MCP" untuk menu ikon awan; isinya dibaca ulang tiap submenu dibuka.
    func menuItem() -> NSMenuItem {
        let i = NSMenuItem(title: "MCP", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "MCP")
        sub.delegate = self
        i.submenu = sub
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, entries: MCPList.read(), hasCtl: DeskCtl.locate() != nil)
    }

    func fill(_ menu: NSMenu, entries: [MCPEntry]?, hasCtl: Bool) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        func note(_ t: String) {
            let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        func action(_ t: String, _ sel: Selector, _ value: Any? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: "")
            i.target = self
            i.representedObject = value
            i.isEnabled = hasCtl
            return i
        }
        if !hasCtl { note("deskctl tidak ditemukan (jalankan install.sh)") }
        if let entries {
            if entries.isEmpty { note("Belum ada MCP") }
            for e in entries {
                let i = action(e.name, #selector(toggle(_:)), e.name)
                i.state = e.enabled ? .on : .off
                i.toolTip = "\(e.type) · klik untuk \(e.enabled ? "menonaktifkan" : "mengaktifkan")"
                menu.addItem(i)
            }
        } else {
            note("mcp.json tidak valid")
        }
        menu.addItem(.separator())
        menu.addItem(action("Tambah MCP…", #selector(showAdd)))
        let imp = NSMenuItem(title: "Impor dari", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (id, label) in Self.sources { sub.addItem(action(label, #selector(importFrom(_:)), id)) }
        imp.submenu = sub
        imp.isEnabled = hasCtl
        menu.addItem(imp)
        menu.addItem(action("Sinkronkan sekarang", #selector(syncNow)))
        menu.addItem(action("Status per AI", #selector(showStatus)))
        menu.addItem(action("Buka mcp.json", #selector(openList)))
    }

    static func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = String(text.prefix(2500))
        a.runModal()
    }

    private func runAndShow(_ args: [String], _ title: String) {
        DeskCtl.run(args) { r in Self.alert(r.code == 0 ? title : "\(title): ada masalah", r.text) }
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let off = sender.state == .on
        runAndShow(["mcp", off ? "disable" : "enable", name, "--sync"], "MCP \(name) \(off ? "dinonaktifkan" : "diaktifkan")")
    }

    @objc private func syncNow() { runAndShow(["mcp", "sync"], "Sinkron MCP") }

    @objc private func showStatus() { runAndShow(["mcp", "status"], "Status MCP per AI") }

    @objc private func importFrom(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        // Tanpa --sync: pengguna melihat dulu apa yang diimpor, lalu menyinkronkan.
        runAndShow(["mcp", "import", id], "Impor MCP")
    }

    @objc private func showAdd() { MCPAddWindow.show() }

    @objc private func openList() {
        DeskCtl.run(["mcp", "path"]) { r in
            guard r.code == 0 else { Self.alert("Buka mcp.json: ada masalah", r.text); return }
            let url = URL(fileURLWithPath: r.text)
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

// MARK: - Jendela "Tambah MCP"

@MainActor
final class MCPForm: ObservableObject {
    struct Row: Identifiable {
        let id = UUID()
        var key = ""
        var value = ""
        var secret = false
    }

    @Published var name = ""
    @Published var type = "stdio"
    @Published var command = ""
    @Published var url = ""
    @Published var rows: [Row] = []
    @Published var error = ""
    @Published var busy = false

    var isStdio: Bool { type == "stdio" }

    var complete: Bool {
        let target = isStdio ? command : url
        return !name.trimmingCharacters(in: .whitespaces).isEmpty && !target.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Definisi untuk `deskctl mcp add --json -` (lewat stdin, supaya rahasia tidak tampak di daftar proses).
    func payload() -> [String: Any] {
        var d: [String: Any] = ["name": name.trimmingCharacters(in: .whitespaces), "type": type]
        if isStdio { d["commandLine"] = command } else { d["url"] = url.trimmingCharacters(in: .whitespaces) }
        var values: [String: String] = [:]
        var secret: [String] = []
        for r in rows {
            let k = r.key.trimmingCharacters(in: .whitespaces)
            guard !k.isEmpty else { continue }
            values[k] = r.value
            if r.secret { secret.append(k) }
        }
        d[isStdio ? "env" : "headers"] = values
        d["secret"] = secret
        return d
    }

    func payloadText() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: payload()) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func save(close: @escaping @MainActor () -> Void) {
        busy = true
        error = ""
        DeskCtl.run(["mcp", "add", "--json", "-", "--sync"], input: payloadText()) { [weak self] r in
            self?.busy = false
            // Gagal sebelum tersimpan: tetap di jendela. Sudah tersimpan: tutup dan tampilkan hasil sinkron.
            if r.code != 0 && !r.text.contains("disimpan") { self?.error = r.text; return }
            close()
            MCPMenu.alert(r.code == 0 ? "MCP ditambahkan" : "MCP disimpan, sinkron bermasalah", r.text)
        }
    }
}

struct MCPAddView: View {
    @ObservedObject var form: MCPForm
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Nama (huruf, angka, - _)", text: $form.name)
            Picker("Jenis", selection: $form.type) {
                Text("stdio (perintah)").tag("stdio")
                Text("http").tag("http")
                Text("sse").tag("sse")
            }
            .pickerStyle(.segmented)
            if form.isStdio {
                TextField("Perintah, mis. npx -y @modelcontextprotocol/server-filesystem ~/Dokumen", text: $form.command)
            } else {
                TextField("URL, mis. https://mcp.contoh.com/mcp", text: $form.url)
            }
            HStack {
                Text(form.isStdio ? "Environment" : "Header").font(.headline)
                Spacer()
                Button("Tambah baris") { form.rows.append(MCPForm.Row()) }
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($form.rows) { $row in
                        HStack(spacing: 6) {
                            TextField(form.isStdio ? "NAMA" : "Nama header", text: $row.key).frame(width: 150)
                            if row.secret {
                                SecureField("nilai rahasia", text: $row.value)
                            } else {
                                TextField("nilai", text: $row.value)
                            }
                            Toggle("rahasia", isOn: $row.secret).toggleStyle(.checkbox)
                            Button { form.rows.removeAll { $0.id == row.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                .padding(2)
            }
            .frame(height: 110)
            Text("Nama yang tampak seperti token/kunci otomatis disimpan sebagai rahasia. Setelah disimpan, MCP disalin ke semua AI yang terpasang.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !form.error.isEmpty {
                Text(form.error).font(.caption).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
            }
            HStack {
                if form.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Batal") { close() }.keyboardShortcut(.cancelAction)
                Button("Simpan & sinkronkan") { form.save(close: close) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!form.complete || form.busy)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
        .frame(width: 520)
    }
}

/// App tanpa menu utama (accessory): ⌘X ⌘C ⌘V ⌘A ⌘Z ditangani di sini supaya token bisa ditempel.
private final class MCPKeyWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        let actions: [String: Selector] = ["x": #selector(NSText.cut(_:)), "c": #selector(NSText.copy(_:)),
                                           "v": #selector(NSText.paste(_:)), "a": #selector(NSText.selectAll(_:)),
                                           "z": Selector(("undo:"))]
        guard let sel = actions[event.charactersIgnoringModifiers ?? ""] else { return false }
        return NSApp.sendAction(sel, to: nil, from: self)
    }
}

@MainActor
enum MCPAddWindow {
    private static var window: NSWindow?

    static func show() {
        if window?.isVisible != true {
            let close: @MainActor () -> Void = { window?.close(); window = nil }
            let host = NSHostingController(rootView: MCPAddView(form: MCPForm(), close: close))
            let w = MCPKeyWindow(contentViewController: host)
            w.styleMask = [.titled, .closable]
            w.title = "Tambah MCP"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
