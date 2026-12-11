import Foundation

// MARK: - `DeskWidgets --selftest ideas`
//
// Widget Rencana Ide (IdeasWidget.swift): target + urutan kelompok (sama dengan deskwidgets/core.py), status, parser
// ideas.json (juga file yang ditulis deskctl), aturan config (default nyala di semua profil, config lama tanpa migrasi,
// widgets.disabled mematikan), layout tiap profil, lalu tambah / ubah / hapus / "Jadikan tugas" di folder sementara.
// Tidak menulis config.json atau folder data pengguna.

extension SelfTest {
    @MainActor
    static func ideas() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }

        // Target
        let tcases: [(String, String?)] = [("", "nanti"), ("Later", "nanti"), ("bulan-ini", "bulan ini"), ("BULAN_INI", "bulan ini"),
                                           ("depan", "bulan depan"), ("q", "kuartal ini"), ("2027-01", "2027-01"), ("2027-1", "2027-01"),
                                           ("2027-13", nil), ("kemarin", nil), ("01-2027", nil)]
        let bad = tcases.filter { Ideas.normalizeTarget($0.0) != $0.1 }.map(\.0)
        expect(bad.isEmpty, "target: alias + YYYY-MM \(bad)")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jakarta")!
        let nov = cal.date(from: DateComponents(year: 2026, month: 11, day: 20))!
        let dec = cal.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        func it(_ id: String, _ t: String, _ st: String = "ide", _ pr: String = "Sedang") -> IdeaItem {
            IdeaItem(id: id, title: "t\(id)", note: "", target: t, priority: pr, status: st, taskId: "", taskProfile: "")
        }
        let items = [it("1", "nanti"), it("2", "2027-01"), it("3", "kuartal ini"), it("4", "bulan depan"), it("5", "bulan ini"),
                     it("6", "2026-09"), it("7", "2026-12")]
        let order = Ideas.grouped(items, today: nov, calendar: cal).map(\.target)
        expect(order == ["2026-09", "bulan ini", "bulan depan", "kuartal ini", "2026-12", "2027-01", "nanti"],
               "kelompok: terdekat dulu, nanti terakhir (Nov) \(order)")
        let order2 = Array(Ideas.grouped(items, today: dec, calendar: cal).map(\.target).prefix(4))
        expect(order2 == ["2026-09", "bulan ini", "kuartal ini", "2026-12"], "kelompok: Des, kuartal ini sebelum bulan depan \(order2)")
        let inGroup = Ideas.grouped([it("1", "nanti", "selesai", "Tinggi"), it("2", "nanti", "ide", "Rendah"), it("10", "nanti", "ide", "Tinggi"),
                                     it("3", "nanti", "dibuang"), it("4", "nanti", "direncanakan", "Tinggi")]).first?.items.map(\.id) ?? []
        expect(inGroup == ["4", "10", "2", "1", "3"], "dalam kelompok: terbuka dulu, prioritas, id \(inGroup)")
        expect(Ideas.label("2027-01") == "Jan 2027" && Ideas.label("bulan depan") == "Bulan depan" && Ideas.label("nanti") == "Nanti", "judul kelompok")
        expect(Ideas.statuses.map(Ideas.next) == ["direncanakan", "dikerjakan", "selesai", "ide", "ide"], "klik status: maju, selesai/dibuang -> ide")

        // Parser (format yang ditulis deskctl ide add / ditulis tangan)
        let parsed = Ideas.parse(["ideas": [
            ["id": "1", "title": "Ekspor PDF", "note": "klien", "target": "bulan depan", "priority": "Tinggi", "status": "dikerjakan",
             "createdAt": "2026-12-11T10:00:00+07:00", "taskId": "4", "taskProfile": "marketing"],
            ["title": "Tanpa id", "target": "aneh", "status": "??", "priority": "x"], ["id": 9, "title": "  "], ["id": 5, "title": "Angka"]]])
        expect(parsed.count == 3 && parsed[0].taskId == "4" && parsed[0].note == "klien" && parsed[0].status == "dikerjakan",
               "parse: field deskctl")
        expect(parsed[1].id == "2" && parsed[1].target == "nanti" && parsed[1].status == "ide" && parsed[1].priority == "Sedang"
               && parsed[2].id == "5", "parse: nilai tak dikenal -> bawaan, id angka / posisi")

        // Config: default nyala di semua profil, config lama tanpa migrasi; widgets.disabled mematikan
        let d = UserDefaults(suiteName: "deskwidgets.selftest.ideas.\(ProcessInfo.processInfo.processIdentifier)")!
        func cfg(_ o: [String: Any]) -> ConfigValue { AppConfig.parse(o, defaults: d) }
        expect(ProfileKind.allCases.allSatisfy { $0.available.contains("ideas") } && WidgetID.defaultOn.contains("ideas"),
               "tersedia di semua profil (menu Widget)")
        let olds: [[String: Any]] = [
            ["org": "o", "repos": []],                                                         // config lama (tanpa version)
            ["version": 2, "widgets": ["enabled": ["audit", "prompt"]]],
            ["version": 2, "profile": ["name": "marketing"], "widgets": ["byProfile": ["marketing": ["notes"]]]],
            ["version": 2, "profile": ["name": "design"]],
        ]
        expect(olds.allSatisfy { cfg($0).isEnabled("ideas") }, "config lama / baru, semua profil: nyala")
        let off: [String: Any] = ["version": 2, "profile": ["name": "marketing"],
                                  "widgets": ["byProfile": ["marketing": ["notes", "ideas"]], "disabled": ["ide"]]]
        expect(!cfg(off).isEnabled("ideas") && cfg(off).isEnabled("notes"), "widgets.disabled (alias \"ide\") mematikan; byProfile tidak menyalakan")
        expect(WidgetID.normalize("rencana-ide") == "ideas" && WidgetID.title("ideas", .design) == "Rencana Ide", "alias + judul menu")
        for p in ProfileKind.allCases {
            for k in ThemeKind.allCases {
                let s = Layouts.spec("ideas", k, p)
                expect(Layouts.table(k, p).contains { $0.id == "ideas" } && s.cardSize.width >= Layouts.minCard.width,
                       "layout \(p.rawValue)/\(k.rawValue): \(Int(s.cardSize.width))x\(Int(s.cardSize.height)) di \(Int(s.defaultTopLeft.x)),\(Int(s.defaultTopLeft.y))")
            }
        }

        // Terapkan: pencocokan repo (sama dengan core.py idea_repo_match) + teks ke PM
        let rc = cfg(["version": 2, "org": "o", "repos": [
            ["name": "tickethub-app", "label": "app"],
            ["name": "tickethub-stack", "label": "stack", "keywords": ["api", "endpoint"]],
            ["name": "tickethub-bot", "label": "bot", "keywords": "telegram, wa"]]])
        func idea(_ title: String, note: String = "", repo: String = "") -> IdeaItem {
            IdeaItem(id: "7", title: title, note: note, target: "2027-01", priority: "Tinggi", status: "ide", taskId: "", taskProfile: "", repo: repo)
        }
        func m(_ i: IdeaItem) -> String {
            let r = Ideas.matchRepo(i, rc)
            return "\(r.repo?.label ?? "-")|\(r.via)|\(r.choices.map(\.label).joined(separator: ","))"
        }
        expect(rc.repos.map(\.keywords) == [[], ["api", "endpoint"], ["telegram", "wa"]], "config: repos[].keywords (daftar / teks koma)")
        expect(m(idea("perbaiki api di app", repo: "bot")) == "bot|field|bot", "repo: field ide menang")
        expect(m(idea("x di stack", repo: "hilang")).hasPrefix("stack|teks"), "repo: field tak dikenal diabaikan")
        let named = ["Cache hotel di stack", "tickethub-app: foto", "lanjutkan app#12", "o/tickethub-bot ganti nama", "STACK: rate limit"]
        expect(named.allSatisfy { m(idea($0)).contains("|teks|") }, "repo: disebut di judul (label / nama / owner/nama / app#12)")
        expect(m(idea("Ide baru", note: "kerjakan di stack")).hasPrefix("stack|teks"), "repo: disebut di catatan")
        expect(m(idea("apps stacking my-app")) == "-||app,stack,bot", "repo: bagian kata lain bukan sebutan")
        expect(m(idea("endpoint baru untuk harga")) == "stack|kata kunci|stack" && m(idea("notifikasi telegram")) == "bot|kata kunci|bot",
               "repo: kata kunci repos[].keywords")
        expect(m(idea("endpoint harga di app")).hasPrefix("app|teks"), "repo: sebutan menang atas kata kunci")
        expect(m(idea("samakan app dan stack")) == "-||app,stack" && m(idea("api untuk telegram")) == "-||stack,bot"
               && m(idea("Ide tanpa petunjuk")) == "-||app,stack,bot", "repo: ambigu / tidak ada -> tidak menebak, pilihan")
        let txt = Ideas.applyText(IdeaItem(id: "7", title: "Cache hotel", note: "pakai redis", target: "2027-01", priority: "Tinggi",
                                           status: "ide", taskId: "", taskProfile: ""))
        expect(txt == "[Widget Ide #7] Terapkan ide: Cache hotel\npakai redis\nTarget: Jan 2027 · Prioritas: Tinggi\n"
               + "Buat tugasnya (deskctl audit add) lalu kerjakan sesuai alur biasa.", "teks Terapkan sama dengan deskctl ide apply")
        let pmPanes = PMRouter.pmPanes([["pane_id": "wY:p1", "tab_id": "wY:t1", "workspace_id": "wY", "agent": "claude", "label": "stack/pm"],
                                        ["pane_id": "wY:p2", "tab_id": "wY:t2", "workspace_id": "wY", "agent": "claude", "label": "stack/prog-1"]],
                                       tabs: ["wY:t1": "pm", "wY:t2": "prog-1"], workspaces: ["wY": "stack"], rules: PMRules())
        let stackRef = rc.repo("stack")!
        let cands = RepoPM.candidates(stackRef, rc, sessions: [], herdrPMs: pmPanes, rules: PMRules())
        expect(cands.map(\.pane) == ["wY:p1"] && RepoPM.candidates(rc.repo("bot")!, rc, sessions: [], herdrPMs: pmPanes, rules: PMRules()).isEmpty,
               "PM repo: stack/pm (bukan prog-1); bot tanpa PM -> kosong (tidak dikirim)")

        // File di folder sementara
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deskwidgets-ideas-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let url = tmp.appendingPathComponent("ideas.json")
        func raw() -> [[String: Any]] { DataFile.read(url)?["ideas"] as? [[String: Any]] ?? [] }
        expect(Ideas.add(url: url, title: "  Ekspor PDF ", target: "bulan-depan", priority: "Tinggi", note: "klien") == "1"
               && Ideas.add(url: url, title: "Dark mode") == "2" && Ideas.add(url: url, title: "  ") == nil
               && Ideas.add(url: url, title: "x", target: "kemarin") == nil, "tambah: id berurut, kosong / target salah ditolak")
        let first = raw().first ?? [:]
        expect(first["title"] as? String == "Ekspor PDF" && first["target"] as? String == "bulan depan" && first["status"] as? String == "ide"
               && first["note"] as? String == "klien" && CalendarBridge.parseDate(first["createdAt"]) != nil && raw()[1]["note"] == nil,
               "tambah: field seperti deskctl ide add")
        expect(Ideas.set(url: url, id: "2", ["status": "direncanakan", "target": "2027-3", "priority": "Rendah"])
               && raw()[1]["target"] as? String == "2027-03" && raw()[1]["updatedAt"] != nil, "ubah status / target / prioritas")
        expect(!Ideas.set(url: url, id: "2", ["status": "review"]) && !Ideas.set(url: url, id: "2", ["title": " "])
               && !Ideas.set(url: url, id: "77", ["status": "selesai"]), "nilai / id tak dikenal ditolak")
        expect(Ideas.set(url: url, id: "1", ["note": ""]) && raw()[0]["note"] == nil, "catatan kosong = dihapus")
        expect(Ideas.set(url: url, id: "2", ["repo": "stack", "appliedAt": "2026-12-11T10:00:00+07:00", "appliedTo": "stack/pm"])
               && Ideas.parse(DataFile.read(url) ?? [:])[1].repo == "stack" && Ideas.parse(DataFile.read(url) ?? [:])[1].appliedTo == "stack/pm"
               && Ideas.set(url: url, id: "2", ["repo": ""]) && raw()[1]["repo"] == nil, "repo / appliedAt / appliedTo disimpan; repo kosong = dihapus")

        // Jadikan tugas
        let fresh = tmp.appendingPathComponent("baru", isDirectory: true)       // pengguna baru: audit.json belum ada
        let freshIdeas = fresh.appendingPathComponent("ideas.json")
        _ = Ideas.add(url: freshIdeas, title: "Pertama")
        let freshAudit = DataFile.read(fresh.appendingPathComponent("audit.json"))
        expect(freshAudit == nil && Ideas.makeTask(ideasURL: freshIdeas, id: "1", profile: .developer, tasksDir: fresh) == .created("1"),
               "developer tanpa audit.json: dibuat (seperti deskctl audit add)")
        let created = DataFile.read(fresh.appendingPathComponent("audit.json")) ?? [:]
        expect(created["title"] as? String == "Audit UI" && (created["items"] as? [[String: Any]])?.first?["task"] as? String == "Pertama"
               && (DataFile.read(freshIdeas)?["ideas"] as? [[String: Any]])?.first?["taskProfile"] as? String == "developer",
               "audit.json baru: judul Audit UI, tugas dari ide, ide tertaut")
        expect(Ideas.makeTask(ideasURL: url, id: "1", profile: .marketing, tasksDir: tmp) == .created("1"), "jadikan tugas (marketing)")
        let task = (DataFile.read(tmp.appendingPathComponent("tasks-marketing.json"))?["items"] as? [[String: Any]])?.first ?? [:]
        expect(task["task"] as? String == "Ekspor PDF" && task["area"] as? String == "Ide" && task["priority"] as? String == "Tinggi"
               && task["estimateMin"] as? Int == 30 && task["note"] == nil && task["status"] as? String == "belum",
               "tugas: seperti deskctl ide task (area Ide, estimasi 30)")
        expect(raw()[0]["status"] as? String == "dikerjakan" && raw()[0]["taskId"] as? String == "1"
               && raw()[0]["taskProfile"] as? String == "marketing", "ide -> dikerjakan + taut ke tugas")
        expect(Ideas.makeTask(ideasURL: url, id: "1", profile: .marketing, tasksDir: tmp) == .alreadyTask("1"), "tidak dibuat dua kali")
        try? JSONSerialization.data(withJSONObject: ["title": "Audit UI", "items": [["id": "7", "task": "lama"]]])
            .write(to: tmp.appendingPathComponent("audit.json"))
        expect(Ideas.makeTask(ideasURL: url, id: "2", profile: .developer, tasksDir: tmp) == .created("8"), "developer: ke audit.json yang ada")

        expect(Ideas.remove(url: url, id: "1") && raw().count == 1 && !Ideas.remove(url: url, id: "1"), "hapus")
        try? "{rusak".write(to: url, atomically: true, encoding: .utf8)
        expect(Ideas.add(url: url, title: "x") == nil && (try? String(contentsOf: url, encoding: .utf8)) == "{rusak", "file rusak tidak ditimpa")
        print(fails == 0 ? "ideas: semua lulus" : "ideas: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }
}
