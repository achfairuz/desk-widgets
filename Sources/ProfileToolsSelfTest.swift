import AppKit
import SwiftUI

// MARK: - `DeskWidgets --selftest tools` dan `--selftest resize`
//
// tools : widget alat per profil (set widget per profil, default nyala + widgets.disabled, katalog app dengan
//         folder Applications palsu, status terpasang / web / belum terpasang, tautan Figma, rencana konten, hasil
//         mdfind, cache PR), tata letak fleksibel (FlowLayout melipat chip utuh). File uji di folder sementara.
// resize: ukuran kartu (kunci, batas min/maks, sisi kiri-atas tetap) + event mouse buatan di pegangan sudut kanan
//         bawah jendela offscreen: kartu membesar, ukuran disimpan (UserDefaults uji), "Kunci posisi" menahan.
@MainActor
enum ProfileToolsSelfTest {
    private static var fails = 0
    private static func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }

    static func tools() -> Int32 {
        fails = 0
        let d = UserDefaults(suiteName: "deskwidgets.selftest.tools.\(ProcessInfo.processInfo.processIdentifier)")!
        func cfg(_ o: [String: Any]) -> ConfigValue { AppConfig.parse(o, defaults: d) }
        func on(_ c: ConfigValue) -> [String] { c.profile.available.filter { c.isEnabled($0) && $0 != "ideas" } }   // ideas: --selftest ideas

        // Set widget per profil
        let base: [String: Any] = ["version": 2, "terminal": ["backend": "tmux"], "widgets": ["enabled": ["audit", "prompt"]]]
        expect(on(cfg(base)) == ["audit", "prompt", "devtools"], "developer: Alat Dev default nyala \(on(cfg(base)))")
        var m = base; m["profile"] = ["name": "marketing"]
        expect(on(cfg(m)).last == "channels" && !cfg(m).isEnabled("devtools") && !cfg(m).isEnabled("designtools"),
               "marketing: Kanal Marketing saja")
        expect(!ProfileKind.marketing.available.contains("moodboard") && !ProfileKind.design.available.contains("kpi"),
               "set widget berbeda: marketing tanpa Moodboard, desain tanpa KPI")
        var ds = base; ds["profile"] = ["name": "design"]
        ds["widgets"] = ["enabled": ["audit"], "disabled": ["designtools"], "byProfile": ["design": ["timer", "designtools"]]]
        expect(on(cfg(ds)) == ["timer"], "desain: widgets.disabled mematikan Alat Desain; byProfile tidak menyalakannya")
        expect(WidgetID.normalize("alat-desain") == "designtools" && WidgetID.normalize("kanal") == "channels"
               && WidgetID.normalize("dev-tools") == "devtools", "alias id widget alat")
        expect(WidgetID.title("designtools", .design) == "Alat Desain", "judul menu")
        expect(ProfileKind.design.taskCategories == ["Desain", "Review", "Handoff"] && ProfileKind.marketing.taskCategories == ["Konten", "Iklan", "Laporan"]
               && ProfileKind.developer.taskCategories.isEmpty, "kategori tugas per profil")
        expect(ProfileKind.design.timerPresets != ProfileKind.developer.timerPresets && ProfileKind.marketing.notesTitle != "Catatan",
               "preset timer + judul catatan per profil")

        // Katalog app dengan folder palsu
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deskwidgets-tools-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: tmp.appendingPathComponent("Applications/FigCraft.app"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: tmp.appendingPathComponent("Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let oldDirs = ToolApp.appDirs, oldLookup = ToolApp.bundleLookup
        ToolApp.appDirs = [tmp.appendingPathComponent("Applications")]
        ToolApp.bundleLookup = { _ in nil }
        let t = Dictionary(uniqueKeysWithValues: ToolEntry.resolve(ToolCatalog.design).map { ($0.id, $0) })
        expect(t["figcraft"]?.status == .installed(tmp.appendingPathComponent("Applications/FigCraft.app")), "FigCraft terpasang -> Buka")
        expect(t["photoshop"].map { if case .installed(let u) = $0.status { return u.lastPathComponent == "Adobe Photoshop 2025.app" } else { return false } } == true,
               "Photoshop di subfolder versi ditemukan")
        expect(t["figma"]?.status == .web(URL(string: "https://www.figma.com/files")!) && t["figma"]?.subtitle == "Buka di web",
               "Figma tidak terpasang -> Buka di web")
        expect(t["illustrator"] == nil && t["sketch"] == nil, "Illustrator / Sketch disembunyikan bila tidak terpasang")
        ToolApp.appDirs = [tmp.appendingPathComponent("kosong")]
        let none = Dictionary(uniqueKeysWithValues: ToolEntry.resolve(ToolCatalog.design).map { ($0.id, $0) })
        expect(none["photoshop"]?.status == .missing && none["photoshop"]?.subtitle == "Belum terpasang" && none["photoshop"]?.available == false,
               "Photoshop tidak terpasang -> Belum terpasang (tidak bisa diklik)")
        expect(ToolEntry.resolve(ToolCatalog.marketing).allSatisfy(\.available), "kanal marketing selalu bisa dibuka (web)")
        ToolApp.appDirs = oldDirs; ToolApp.bundleLookup = oldLookup

        // Figma
        expect(FigmaLink.normalize("figma.com/design/abc/Landing")?.absoluteString == "https://figma.com/design/abc/Landing"
               && FigmaLink.normalize("https://www.figma.com/file/x") != nil && FigmaLink.normalize("https://evilfigma.com/x") == nil
               && FigmaLink.normalize("https://google.com") == nil && FigmaLink.normalize("") == nil, "tautan Figma: validasi host")
        expect(FigmaLink.title(from: URL(string: "https://www.figma.com/design/abc/Landing-Page%20v2")!) == "Landing Page v2", "tautan Figma: judul dari URL")
        let links = FigmaLink.parse(["figma": [["url": "https://www.figma.com/design/a/Home"], ["url": ""], ["id": 7, "title": "X", "url": "figma.com/x"]]])
        expect(links.count == 2 && links[0].title == "Home" && links[0].id == "1" && links[1].id == "7", "design-tools.json: parse")

        // Rencana konten
        let now = Date()
        func day(_ n: Int) -> String { ContentPlanItem.dayFmt.string(from: Calendar.current.date(byAdding: .day, value: n, to: now)!) }
        let plan = ContentPlanItem.parse(["items": [
            ["id": "1", "date": day(-2), "title": "Lewat belum tayang", "status": "draft"],
            ["id": "2", "date": day(-1), "title": "Lewat tayang", "status": "published"],
            ["id": "3", "date": day(3), "title": "Minggu ini", "status": "scheduled"],
            ["id": "4", "date": day(9), "title": "Jauh"], ["date": "bukan-tanggal", "title": "x"]]])
        expect(plan.count == 4 && plan[1].status == "tayang" && plan[2].status == "terjadwal" && plan[3].status == "ide", "content-plan.json: parse + alias status")
        expect(ContentPlanItem.upcoming(plan, today: now).map(\.id) == ["1", "3"], "kalender konten: 7 hari + terlambat yang belum tayang")
        expect(ContentPlanItem.next("ide") == "draft" && ContentPlanItem.next("tayang") == "ide", "kalender konten: urutan status")
        let home = NSHomeDirectory()
        let out = "/a/b.figcraft\n\(home)/Library/x.figcraft\n/a/c.figcraft\n/a/b.figcraft\nrelatif.figcraft\n/a/hilang.figcraft\n"
        let dates = ["/a/b.figcraft": Date(timeIntervalSince1970: 100), "/a/c.figcraft": Date(timeIntervalSince1970: 200),
                     "\(home)/Library/x.figcraft": Date()]
        let rf = RecentFiles.parse(out, limit: 5) { dates[$0] }
        expect(rf.map(\.url.path) == ["/a/c.figcraft", "/a/b.figcraft"], "file terbaru: urut tanggal, tanpa Library / duplikat / hilang")
        expect(RecentFiles.query("psd") == "kMDItemFSName == \"*.psd\"c", "file terbaru: query Spotlight")

        // Cache PR
        let prs = DevPR.parse([["number": 12, "title": "Fix", "url": "https://github.com/o/r/pull/12", "isDraft": true,
                                "repository": ["nameWithOwner": "o/r", "name": "r"], "updatedAt": "2026-12-05T10:00:00Z"],
                               ["number": 3, "title": "tanpa repo", "url": "u"]])
        expect(prs.count == 1 && prs[0].id == "o/r#12" && prs[0].draft && prs[0].updatedAt != nil, "gh search prs: parse")
        expect(DevPR.parse([prs[0].json]) == prs, "dev-prs.json: tulis lalu baca sama")

        // FlowLayout: chip tidak pernah dipecah, melipat ke baris berikut
        let chips = HStack { FlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(["Semua 31", "Aktif 12", "Menunggu PR 1", "Hold 2", "Belum 3", "Selesai 11", "Batal 3"], id: \.self) {
                Text($0).font(.system(size: 11)).lineLimit(1).fixedSize().padding(.horizontal, 8)
            }
        } }
        for (w, rowsMax) in [(CGFloat(180), 4), (320, 3), (700, 1)] {
            let host = NSHostingView(rootView: chips.frame(width: w))
            let h = host.fittingSize.height
            let one = NSHostingView(rootView: Text("Semua 31").font(.system(size: 11))).fittingSize.height
            expect(h <= one * CGFloat(rowsMax) + 5 * CGFloat(rowsMax - 1) + 2, "FlowLayout lebar \(Int(w)): \(Int(h))pt (maks \(rowsMax) baris, teks satu baris)")
        }
        print(fails == 0 ? "tools: semua lulus" : "tools: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }

    static func resize() -> Int32 {
        fails = 0
        NSApplication.shared.setActivationPolicy(.prohibited)
        let d = UserDefaults(suiteName: "deskwidgets.selftest.resize.\(ProcessInfo.processInfo.processIdentifier)")!
        defer { d.removePersistentDomain(forName: "deskwidgets.selftest.resize.\(ProcessInfo.processInfo.processIdentifier)") }
        let pad = Theme.shadowPad
        expect(Layouts.sizeKey("audit", .pastel, .developer) == "size.audit" && Layouts.sizeKey("audit", .comic, .developer) == "size.comic.audit"
               && Layouts.sizeKey("kpi", .anime, .marketing) == "size.marketing.kpi" && Layouts.sizeKey("designtools", .comic, .design) == "size.design.comic.designtools",
               "kunci ukuran = kunci posisi per profil + tema")
        let spec = Layouts.spec("audit", .pastel, .design)
        expect(Layouts.cardSize(spec, .pastel, .design, defaults: d) == spec.cardSize, "tanpa ukuran tersimpan -> ukuran bawaan")
        Layouts.saveCardSize(NSSize(width: 610, height: 720), id: "audit", .pastel, .design, defaults: d)
        expect(Layouts.cardSize(spec, .pastel, .design, defaults: d) == NSSize(width: 610, height: 720)
               && Layouts.cardSize(spec, .comic, .design, defaults: d) == spec.cardSize
               && Layouts.cardSize(spec, .pastel, .marketing, defaults: d) == spec.cardSize, "ukuran tersimpan per profil + tema")
        Layouts.saveCardSize(NSSize(width: 20, height: 99999), id: "audit", .pastel, .design, defaults: d)
        expect(Layouts.cardSize(spec, .pastel, .design, defaults: d) == NSSize(width: Layouts.minCard.width, height: Layouts.maxCard.height),
               "ukuran tersimpan dibatasi min/maks")
        expect(Layouts.clampCard(NSSize(width: 100, height: 40), default: NSSize(width: 280, height: 84)) == NSSize(width: 220, height: 84),
               "minimum tidak lebih besar dari ukuran bawaan (kartu herdr)")
        let start = NSRect(x: 100, y: 100, width: 400 + pad * 2, height: 300 + pad * 2)
        let r = Layouts.resized(start, dx: 60, dy: -40, default: NSSize(width: 400, height: 300), screen: NSRect(x: 0, y: 0, width: 1440, height: 900))
        expect(r.minX == start.minX && r.maxY == start.maxY && r.width == start.width + 60 && r.height == start.height + 40,
               "tarik sudut: kiri-atas tetap, lebar +60, tinggi +40")
        let big = Layouts.resized(start, dx: 5000, dy: -5000, default: NSSize(width: 400, height: 300), screen: NSRect(x: 0, y: 0, width: 1440, height: 900))
        expect(big.width == Layouts.maxCard.width + pad * 2 && big.height == 900, "dibatasi ukuran maksimum dan tinggi layar")

        // Event mouse buatan di pegangan
        let realMouse = ResizeGripView.mouseLocation, realDefaults = ResizeGripView.defaults
        defer { ResizeGripView.mouseLocation = realMouse; ResizeGripView.defaults = realDefaults; WidgetLock.testOverride = nil }
        ResizeGripView.defaults = d
        WidgetLock.testOverride = false
        var mouse = NSPoint(x: 500, y: 500)
        ResizeGripView.mouseLocation = { mouse }
        let kind = ThemeManager.shared.kind, profile = ProfileState.shared.kind
        let nspec = Layouts.spec("notes", kind, profile)
        let size = NSSize(width: nspec.cardSize.width + pad * 2, height: nspec.cardSize.height + pad * 2)
        let w = WidgetWindow(id: "notes", size: size)
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let host = NSHostingView(rootView: ResizableCard(content: NotesWidget(store: NotesStore()).frame(maxWidth: .infinity, maxHeight: .infinity))
            .environment(\.palette, kind.palette).environment(\.profile, profile))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        w.contentView = host
        w.orderFrontRegardless()
        defer { w.orderOut(nil); w.contentView = nil }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        func grips(_ v: NSView) -> [ResizeGripView] { (v as? ResizeGripView).map { [$0] } ?? [] + v.subviews.flatMap(grips) }
        guard let g = grips(host).first else { expect(false, "pegangan ubah ukuran ada"); return 1 }
        let at = g.convert(NSPoint(x: g.bounds.midX, y: g.bounds.midY), to: nil)
        expect(host.hitTest(at) === g, "klik di sudut kanan bawah sampai ke pegangan")
        func send(_ type: NSEvent.EventType) {
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                          pressure: type == .leftMouseUp ? 0 : 1) { w.sendEvent(e) }
        }
        let f0 = w.frame
        send(.leftMouseDown)
        mouse = NSPoint(x: 580, y: 450)
        send(.leftMouseDragged)
        send(.leftMouseUp)
        let f1 = w.frame
        expect(f1.width == f0.width + 80 && f1.height == f0.height + 50 && f1.maxY == f0.maxY && f1.minX == f0.minX,
               "tarik pegangan: jendela membesar 80×50, sisi kiri-atas tetap")
        let saved = d.array(forKey: Layouts.sizeKey("notes", kind, profile)) as? [Double]
        expect(saved == [Double(f1.width - pad * 2), Double(f1.height - pad * 2)], "ukuran disimpan saat dilepas \(saved ?? [])")
        WidgetLock.testOverride = true
        expect(host.hitTest(at) !== g, "\"Kunci posisi\": pegangan tidak menerima klik")
        mouse = NSPoint(x: 500, y: 500)
        send(.leftMouseDown)
        mouse = NSPoint(x: 700, y: 300)
        send(.leftMouseDragged)
        send(.leftMouseUp)
        expect(w.frame == f1, "\"Kunci posisi\" menahan ukuran")
        print(fails == 0 ? "resize: semua lulus" : "resize: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }
}
