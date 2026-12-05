import AppKit
import SwiftUI

// MARK: - Widget "Alat Dev" (profil Developer)
//
// Tombol buka Xcode / Android Studio / VS Code / Terminal / GitHub (GitHub Desktop, atau github.com/pulls),
// PR terbuka milik pengguna lewat `gh search prs --author=@me` (tiap 5 menit selama widget tampil, plus tombol
// segarkan; hasil terakhir disimpan di dev-prs.json supaya langsung tampil saat app dibuka), dan repo dari
// config.json `repos` (klik = buka di GitHub). Fitur PM/AI developer yang lain tidak berubah.

struct DevPR: Identifiable, Equatable {
    let repo: String          // owner/nama
    let number: Int
    let title: String
    let url: String
    var draft = false
    var updatedAt: Date?
    var id: String { "\(repo)#\(number)" }

    /// Label repo pendek: label dari config bila ada, selain itu nama repo.
    var repoLabel: String { RepoConfig.label(repo) }

    /// Keluaran `gh search prs --json number,title,repository,url,isDraft,updatedAt` (atau cache dev-prs.json).
    @MainActor static func parse(_ list: [[String: Any]]) -> [DevPR] {
        list.compactMap { d in
            let repo = (d["repository"] as? [String: Any]).flatMap { DataFile.str($0["nameWithOwner"]) } ?? DataFile.str(d["repo"]) ?? ""
            guard let n = (d["number"] as? NSNumber)?.intValue ?? DataFile.str(d["number"]).flatMap({ Int($0) }),
                  let url = DataFile.str(d["url"]), !repo.isEmpty else { return nil }
            return DevPR(repo: repo, number: n, title: DataFile.str(d["title"]) ?? "(tanpa judul)", url: url,
                         draft: d["isDraft"] as? Bool ?? false, updatedAt: CalendarBridge.parseDate(d["updatedAt"]))
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = ["repo": repo, "number": number, "title": title, "url": url, "isDraft": draft]
        if let u = updatedAt { d["updatedAt"] = ManualTasks.iso(u) }
        return d
    }
}

@MainActor
final class DevToolsStore: JSONWatchStore {
    static let cacheURL = DataFile.url("dev-prs.json")
    static let interval: TimeInterval = 300

    @Published var tools: [ToolEntry] = []
    @Published var prs: [DevPR] = []
    @Published var checkedAt: Date?
    /// Masalah terakhir (gh tidak ada / belum login / gagal); nil = baik.
    @Published var problem: String?
    @Published var loading = false
    private var refresher: Timer?

    /// `live: false` = render uji: hanya membaca cache dev-prs.json, tanpa gh dan tanpa timer.
    init(watch: Bool = true, live: Bool = true) {
        super.init(url: Self.cacheURL, watch: watch)
        refreshTools()
        guard live else { return }
        refreshPRs()
        refresher = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTools(); self?.refreshPRs() }
        }
    }

    override func stop() { super.stop(); refresher?.invalidate(); refresher = nil }

    override func parse(_ obj: [String: Any]) {
        let l = DevPR.parse(obj["prs"] as? [[String: Any]] ?? [])
        if l != prs { prs = l }
        checkedAt = CalendarBridge.parseDate(obj["updatedAt"])
        problem = DataFile.str(obj["error"]).flatMap { $0.isEmpty ? nil : $0 }
    }

    func refreshTools() {
        let t = ToolEntry.resolve(ToolCatalog.dev)
        if t != tools { tools = t }
    }

    var repos: [RepoRef] { AppConfig.shared.value.repos }

    /// Ambil PR terbuka milik pengguna lewat gh (di luar main thread), lalu simpan ke cache.
    func refreshPRs() {
        guard !loading else { return }
        guard let gh = PRConflicts.ghPath(PRConflicts.settings()) else {
            problem = "gh belum terpasang (brew install gh, lalu gh auth login)"
            return
        }
        loading = true
        Task { [weak self] in
            let r = await Task.detached(priority: .utility) { Self.runGH(gh) }.value
            guard let self else { return }
            self.loading = false
            let now = Date()
            DataFile.update(Self.cacheURL) { obj in
                obj["updatedAt"] = ManualTasks.iso(now)
                switch r {
                case .success(let data):
                    guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
                        obj["error"] = "jawaban gh tidak terbaca"
                        return true
                    }
                    obj["prs"] = DevPR.parse(raw).map(\.json)
                    obj.removeValue(forKey: "error")
                case .failure(let e):
                    obj["error"] = e.message     // daftar terakhir yang berhasil dipertahankan
                }
                return true
            }
            self.reload(force: true)
        }
    }

    struct GHError: Error { let message: String }

    /// JSON mentah dari gh (diurai di main thread).
    nonisolated static func runGH(_ gh: String, timeout: TimeInterval = 20) -> Result<Data, GHError> {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = ["search", "prs", "--author=@me", "--state=open", "--sort", "updated", "--limit", "20",
                       "--json", "number,title,repository,url,isDraft,updatedAt"]
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return .failure(GHError(message: "gh tidak bisa dijalankan")) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let auth = errText.lowercased().contains("auth") || errText.lowercased().contains("login")
            return .failure(GHError(message: auth ? "gh belum login (gh auth login)" : "gh gagal: \(errText.split(separator: "\n").first ?? "")"))
        }
        return .success(data)
    }
}

struct DevToolsWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: DevToolsStore

    var body: some View {
        KitCard(emoji: "🧰", title: "Alat Dev", captionColor: Comic.cyan, tilt: 0.4) {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(store.tools) { t in ToolTile(entry: t, compact: true) { t.open() } }
                }
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        prSection
                        if !store.repos.isEmpty { repoSection }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private var statusText: String {
        if store.loading { return "memuat…" }
        return store.checkedAt.map { AuditStore.timeFmt.string(from: $0) } ?? ""
    }

    private var prSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ToolSection(title: "PR terbuka saya (\(store.prs.count))") {
                Text(statusText).font(p.body(9.5)).foregroundStyle(p.textSoft).lineLimit(1).fixedSize()
                KitIconButton(system: "arrow.clockwise", help: "Segarkan dari GitHub (gh)", size: 18) { store.refreshPRs() }
            }
            if let e = store.problem {
                Text("⚠︎ \(e)").font(p.body(10)).foregroundStyle(p.isComic ? Comic.red : p.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.prs.isEmpty && store.problem == nil {
                Text(store.checkedAt == nil ? "Belum dicek" : "Tidak ada PR terbuka ✦").font(p.body(10.5)).foregroundStyle(p.textSoft)
            }
            ForEach(store.prs) { pr in
                ToolFileRow(icon: nil, symbol: pr.draft ? "circle.dashed" : "arrow.triangle.pull",
                            title: "\(pr.repoLabel)#\(pr.number) \(pr.title)",
                            detail: pr.draft ? "draft" : (pr.updatedAt.map { RecentFiles.ago($0) } ?? ""),
                            help: pr.url) {
                    if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) }
                }
            }
        }
    }

    private var repoSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ToolSection(title: "Repo")
            FlowLayout(spacing: 5, lineSpacing: 5) {
                ForEach(store.repos, id: \.full) { r in
                    Button(action: { if let u = URL(string: "https://github.com/\(r.full)") { NSWorkspace.shared.open(u) } }) {
                        HStack(spacing: 4) {
                            Image(systemName: "folder").font(.system(size: 9, weight: .bold))
                            Text(r.label).lineLimit(1)
                        }
                        .font(p.isComic ? Comic.title(11) : Theme.font(10.5, .semibold))
                        .foregroundStyle(p.text)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background {
                            if p.isComic {
                                Rectangle().fill(.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                            } else {
                                Capsule().fill(p.soft)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Buka \(r.full) di GitHub")
                }
            }
        }
    }
}
