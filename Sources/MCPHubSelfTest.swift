import AppKit
import SwiftUI

// MARK: - `DeskWidgets --selftest mcp [gambar.png]`
//
// Menu + form tanpa UI; file uji di folder sementara. Dengan env DESKWIDGETS_DESKCTL (path deskctl) form juga
// disimpan sungguhan lewat `deskctl mcp add` ke folder data sementara, TANPA sinkron (konfigurasi AI tidak disentuh).
// Argumen: tulis gambar jendela "Tambah MCP" ke file itu.

@MainActor
enum MCPSelfTest {
    static func run(_ png: String) -> Int32 {
        var failed = 0
        func expect(_ ok: Bool, _ what: String) {
            print("\(ok ? "ok  " : "GAGAL") \(what)")
            if !ok { failed += 1 }
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deskwidgets-selftest-mcp-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let list = tmp.appendingPathComponent("mcp.json")

        expect(MCPList.read(list) == [], "mcp.json belum ada -> daftar kosong")
        try? "{rusak".write(to: list, atomically: true, encoding: .utf8)
        expect(MCPList.read(list) == nil, "mcp.json rusak -> nil")
        try? #"{"servers":{"zeta":{"type":"http","url":"https://x","enabled":false},"alpha":{"command":"npx"}}}"#
            .write(to: list, atomically: true, encoding: .utf8)
        let entries = MCPList.read(list) ?? []
        expect(entries == [MCPEntry(name: "alpha", type: "stdio", enabled: true), MCPEntry(name: "zeta", type: "http", enabled: false)],
               "daftar urut nama, type & enabled terbaca")

        let menu = NSMenu()
        MCPMenu.shared.fill(menu, entries: entries, hasCtl: true)
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        expect(titles == ["alpha", "zeta", "Tambah MCP…", "Impor dari", "Sinkronkan sekarang", "Status per AI", "Buka mcp.json"],
               "isi submenu MCP: \(titles)")
        expect(menu.items[0].state == .on && menu.items[1].state == .off, "centang = aktif")
        expect(menu.items.first { $0.title == "Impor dari" }?.submenu?.items.map(\.title) == MCPMenu.sources.map(\.1), "Impor dari: 5 AI")
        MCPMenu.shared.fill(menu, entries: [], hasCtl: false)
        expect(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled }, "tanpa deskctl semua aksi mati")
        expect(MCPMenu.shared.menuItem().submenu?.delegate === MCPMenu.shared, "submenu diisi saat dibuka")

        expect(DeskCtl.locate(env: [:], home: "/h", exists: { $0 == "/h/.local/bin/deskctl" }) == "/h/.local/bin/deskctl", "deskctl di ~/.local/bin")
        expect(DeskCtl.locate(env: ["DESKWIDGETS_DESKCTL": "/x"], home: "/h", exists: { _ in false }) == nil, "env DESKWIDGETS_DESKCTL menang")

        let form = MCPForm()
        expect(!form.complete, "form kosong belum bisa disimpan")
        form.name = " demo "
        form.command = "npx -y demo-mcp '/a dir'"
        form.rows = [.init(key: "MODE", value: "fast"), .init(key: "DEMO_ID", value: "rahasia-123", secret: true), .init()]
        expect(form.complete, "form stdio lengkap")
        let p = form.payload()
        expect(p["name"] as? String == "demo" && p["commandLine"] as? String == form.command
               && p["env"] as? [String: String] == ["MODE": "fast", "DEMO_ID": "rahasia-123"]
               && p["secret"] as? [String] == ["DEMO_ID"] && p["headers"] == nil, "payload stdio")
        form.type = "http"
        expect(!form.complete, "http butuh url")
        form.url = "https://x/mcp"
        expect(form.payload()["headers"] != nil && form.payload()["env"] == nil && form.payload()["commandLine"] == nil, "payload http pakai header")
        form.type = "stdio"

        if ProcessInfo.processInfo.environment["DESKWIDGETS_DESKCTL"] != nil {
            let env = ["DESKWIDGETS_HOME": tmp.path, "HOME": tmp.path, "DESKWIDGETS_MCP_PATH": ""]
            try? FileManager.default.removeItem(at: list)
            let added = DeskCtl.runSync(["mcp", "add", "--json", "-"], input: form.payloadText(), env: env)
            expect(added.code == 0 && !added.text.contains("rahasia-123"), "deskctl mcp add dari form: \(added.text)")
            expect(MCPList.read(list) == [MCPEntry(name: "demo", type: "stdio", enabled: true)], "muncul di menu")
            let stored = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
            expect(!stored.contains("rahasia-123"), "rahasia tidak ada di mcp.json")
            expect(DeskCtl.runSync(["mcp", "disable", "demo"], env: env).code == 0 && MCPList.read(list)?.first?.enabled == false, "nonaktifkan")
        } else {
            print("lewati uji deskctl (set DESKWIDGETS_DESKCTL=<repo>/deskctl)")
        }

        if !png.isEmpty { expect(render(form, to: png), "gambar jendela Tambah MCP -> \(png)") }
        print(failed == 0 ? "mcp: semua lulus" : "mcp: \(failed) GAGAL")
        return failed == 0 ? 0 : 1
    }

    private static func render(_ form: MCPForm, to path: String) -> Bool {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: MCPAddView(form: form, close: {}).background(Color(nsColor: .windowBackgroundColor)))
        let size = host.fittingSize
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = host
        w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        w.orderOut(nil)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}
