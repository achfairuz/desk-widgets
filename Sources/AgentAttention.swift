import SwiftUI
import AppKit
import UserNotifications

// MARK: - "Agent butuh kamu": agent di pane herdr lain yang menunggu pengguna
//
// Port dari deskwidgets/agents.py (aturan sama, file state sama: AppPaths.support/agent-attention.json, dipakai
// bersama `deskctl agents` / `deskctl watch-agents` / `deskctl serve`).
// Tiap `agents.interval` dtk (default 5): `herdr pane list` → pane dengan agent_status "blocked" → `herdr pane read
// <pane> --source visible` → jenis dialog: trust (percayai folder), permission (izin perintah), choice (pertanyaan /
// pilihan lain), other. Satu peringatan per (pane, jenis): notifikasi + panel mengambang sekali; hilang sendiri saat
// pane tidak blocked lagi. HANYA BACA: tidak pernah mengetik ke pane. "Buka pane" = `herdr agent focus <pane>` +
// jendela Terminal herdr ke depan; "Abaikan" menyembunyikan sampai jenis dialognya berubah.
// config.json: agents.enabled (default true), agents.interval, agents.kinds, agents.notify.

struct AgentAlert: Equatable, Identifiable {
    let id: String
    let pane: String
    var agent: String
    var workspace: String
    var tab: String
    var cwd: String
    let kind: String
    var title: String
    var snippet: [String]
    var since: String
    var dismissed: Bool

    var key: String { AgentAttention.key(pane, kind) }
    var kindLabel: String {
        switch kind {
        case "trust": return "Percayai folder?"
        case "permission": return "Izin"
        case "choice": return "Pertanyaan"
        default: return "Menunggu"
        }
    }
    var icon: String {
        switch kind {
        case "trust": return "folder.badge.questionmark"
        case "permission": return "lock.shield.fill"
        case "choice": return "questionmark.bubble.fill"
        default: return "hourglass"
        }
    }
    var whereText: String { [workspace, tab].filter { !$0.isEmpty }.joined(separator: " / ") }
    var openCommand: String { "herdr agent focus \(pane)" }

    init(id: String, pane: String, agent: String, workspace: String, tab: String, cwd: String, kind: String,
         title: String, snippet: [String], since: String, dismissed: Bool) {
        self.id = id; self.pane = pane; self.agent = agent; self.workspace = workspace; self.tab = tab; self.cwd = cwd
        self.kind = kind; self.title = title; self.snippet = snippet; self.since = since; self.dismissed = dismissed
    }

    init?(json o: [String: Any]) {
        guard let id = o["id"] as? String, let pane = o["pane"] as? String, let kind = o["kind"] as? String else { return nil }
        self.init(id: id, pane: pane, agent: o["agent"] as? String ?? pane, workspace: o["workspace"] as? String ?? "",
                  tab: o["tab"] as? String ?? "", cwd: o["cwd"] as? String ?? "", kind: kind,
                  title: o["title"] as? String ?? "", snippet: o["snippet"] as? [String] ?? [],
                  since: o["since"] as? String ?? "", dismissed: o["dismissed"] as? Bool ?? false)
    }

    var json: [String: Any] {
        ["id": id, "key": key, "pane": pane, "agent": agent, "workspace": workspace, "tab": tab, "cwd": cwd, "kind": kind,
         "title": title, "snippet": snippet, "since": since, "dismissed": dismissed]
    }
}

enum AgentAttention {
    static let kinds = ["trust", "permission", "choice", "other"]
    /// Default agents.kinds: trust folder + izin; menu lain (mis. "Background work is running") harus dinyalakan.
    static let defaultKinds = ["trust", "permission"]
    static func key(_ pane: String, _ kind: String) -> String { "\(pane)|\(kind)" }

    struct Settings: Equatable {
        var enabled = true
        var interval: TimeInterval = 5
        var kinds = AgentAttention.defaultKinds
        var notify = true
    }

    static func settings(_ raw: [String: Any] = AppConfig.shared.raw()) -> Settings {
        var s = Settings()
        guard let a = raw["agents"] as? [String: Any] else { return s }
        if let e = a["enabled"] as? Bool { s.enabled = e }
        if let n = a["notify"] as? Bool { s.notify = n }
        if let i = (a["interval"] as? NSNumber)?.doubleValue { s.interval = max(2, i) }
        if let k = a["kinds"] as? [String] { s.kinds = k.filter(kinds.contains) }
        return s
    }

    // MARK: Layar → jenis dialog (sama dengan agents.classify)

    struct Dialog: Equatable { let kind: String; let title: String; let snippet: [String] }

    static let footers = ["esc to cancel", "enter to confirm", "enter to select", "esc to exit"]
    static let optionRe = try! NSRegularExpression(pattern: #"^(❯\s*)?(\d{1,2})\.\s+(.+)$"#)
    /// Judul kotak izin ("Bash command", "Edit file", "Network request", …).
    static let headerRe = #"(?i)^(?:[A-Z][\w()./ -]{0,40} )?(?:command|file|edit|request|fetch|search|tool)$"#

    static func isSep(_ t: String) -> Bool {
        guard let c = t.first, t.count >= 8 else { return false }
        return "▔─━═▁╌┄┈".contains(c) && t.allSatisfy { $0 == c }
    }

    static func stripBox(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if let f = t.first, "│╭╰".contains(f) {
            t = String(t.drop { "│╭╰─ ".contains($0) }).trimmingCharacters(in: .whitespaces)
        }
        if let l = t.last, "│╮╯".contains(l) {
            while let l2 = t.last, "│╮╯─ ".contains(l2) { t.removeLast() }
        }
        return t
    }

    static func clip(_ s: String, _ n: Int = 160) -> String {
        let t = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return t.count <= n ? t : String(t.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func option(_ l: String) -> String? {
        let ns = l as NSString
        guard let m = optionRe.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
    }

    static func classify(_ screen: String) -> Dialog {
        let clean = screen.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
        var lines = clean.components(separatedBy: "\n").map(stripBox)
        while lines.last?.isEmpty == true { lines.removeLast() }
        let bottom = Array(lines.suffix(45))
        var start = 0
        for i in stride(from: bottom.count - 1, through: 0, by: -1) where isSep(bottom[i]) && bottom[(i + 1)...].contains(where: { !$0.isEmpty }) {
            start = i + 1
            break
        }
        let region = Array(bottom[start...])
        let lowRegion = region.joined(separator: "\n").lowercased()
        let last30 = Array(bottom.suffix(30))
        let lowBottom = last30.joined(separator: "\n").lowercased()
        let opts = region.compactMap(option)
        let firstOpt = region.firstIndex { option($0) != nil }
        let head = Array(firstOpt.map { region[..<$0] } ?? region[...]).filter { l in
            !l.isEmpty && !isSep(l) && !footers.contains { l.lowercased().contains($0) }
        }
        let hasFooter = footers.contains { lowRegion.contains($0) }

        if lowBottom.contains("trust this folder") || lowBottom.contains("do you trust the files") || lowBottom.contains("is this a project you") {
            let path = last30.first { $0.hasPrefix("/") || $0.hasPrefix("~/") } ?? ""
            var q = last30.first { $0.lowercased().contains("trust") && $0.contains("?") } ?? "Is this a project you trust?"
            if let i = q.firstIndex(of: "?") { q = String(q[...i]) }   // kalimatnya berlanjut setelah tanda tanya
            return Dialog(kind: "trust", title: "Trust this folder?", snippet: path.isEmpty ? [clip(q)] : [clip(q), clip(path)])
        }
        let q = head.last { l in
            let x = l.lowercased()
            return x.hasPrefix("do you want to") || x.hasPrefix("would you like to") || x.contains("allow this connection?")
        }
        if q != nil || (!opts.isEmpty && lowRegion.contains("tab to amend")) || (!opts.isEmpty && lowRegion.contains("waiting for permission")) {
            let question = q ?? "Do you want to proceed?"
            // "⚠ … will automatically block this request in 1:33": hitung mundur, bukan detail tetap.
            let rest = head.filter { $0 != question && !$0.hasPrefix("⚠") }
            let header = bottom[max(0, start - 15)...].first { $0.range(of: headerRe, options: .regularExpression) != nil }
            let body = rest.first { $0 != header } ?? ""
            let title = header ?? "Permission"
            let line = header.map { body.isEmpty ? $0 : $0 + ": " + body } ?? (body.isEmpty ? title : body)
            return Dialog(kind: "permission", title: clip(title, 60), snippet: [clip(line), clip(question)])
        }
        if !opts.isEmpty && (hasFooter || opts.count >= 2) {
            let h2 = head.filter { !($0.contains("☐") || $0.contains("☒") || $0.hasPrefix("←")) }
            let hh = h2.isEmpty ? head : h2
            let question = hh.first { $0.hasSuffix("?") } ?? hh.first ?? "Choose an option"
            return Dialog(kind: "choice", title: clip(question, 60),
                          snippet: [clip(question), clip(opts.prefix(4).joined(separator: " / "), 120)])
        }
        if region.contains(where: { $0.range(of: #"(?i)^\s*mcp server .+ requests your input\s*$"#, options: .regularExpression) != nil }) {
            return Dialog(kind: "choice", title: "MCP input", snippet: [clip(head.first ?? "MCP input")])
        }
        let tail = bottom.filter { !$0.isEmpty && !isSep($0) }.suffix(2).map { clip($0) }
        return Dialog(kind: "other", title: "Waiting for you", snippet: Array(tail))
    }

    // MARK: herdr (hanya baca)

    struct Found: Equatable {
        let pane: String, agent: String, workspace: String, tab: String, cwd: String
        let dialog: Dialog
    }

    static func herdrCommand(_ args: [String], _ c: ConfigValue) -> TermCommand {
        TermCommand(exe: c.herdrPath, args: args, env: ["HERDR_SOCKET_PATH": c.herdrSocket])
    }

    static func herdrJSON(_ args: [String], _ c: ConfigValue) -> [String: Any]? {
        let r = ProcRunner.run(herdrCommand(args, c), timeout: 8)
        guard r.status == 0, let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any] else { return nil }
        return obj["result"] as? [String: Any]
    }

    /// Pane yang blocked (nil = herdr tidak bisa ditanya; daftar lama dipertahankan).
    static func scan(_ c: ConfigValue) -> [Found]? {
        guard FileManager.default.isExecutableFile(atPath: c.herdrPath),
              let panes = herdrJSON(["pane", "list"], c)?["panes"] as? [[String: Any]] else { return nil }
        let blocked = panes.filter { $0["agent_status"] as? String == "blocked" && $0["pane_id"] is String }
        if blocked.isEmpty { return [] }
        func map(_ args: [String], _ list: String, _ id: String, _ val: String) -> [String: String] {
            var m: [String: String] = [:]
            for o in (herdrJSON(args, c)?[list] as? [[String: Any]]) ?? [] {
                if let k = o[id] as? String, let v = o[val] as? String { m[k] = v }
            }
            return m
        }
        let names = map(["agent", "list"], "agents", "pane_id", "name")
        let wss = map(["workspace", "list"], "workspaces", "workspace_id", "label")
        let tabs = map(["tab", "list"], "tabs", "tab_id", "label")
        return blocked.map { p in
            let pid = p["pane_id"] as! String
            let r = ProcRunner.run(herdrCommand(["pane", "read", pid, "--source", "visible"], c), timeout: 5)
            let ws = p["workspace_id"] as? String ?? "", tab = p["tab_id"] as? String ?? ""
            let agent = names[pid] ?? p["label"] as? String ?? p["terminal_title_stripped"] as? String ?? p["agent"] as? String ?? pid
            return Found(pane: pid, agent: agent, workspace: wss[ws] ?? ws, tab: tabs[tab] ?? tab,
                         cwd: p["foreground_cwd"] as? String ?? p["cwd"] as? String ?? "",
                         dialog: classify(r.status == 0 ? r.stdout : ""))
        }
    }

    // MARK: State (agent-attention.json)

    static var stateURL: URL { AppPaths.support.appendingPathComponent("agent-attention.json") }

    static func readState() -> (raw: [String: Any], alerts: [AgentAlert]) {
        guard let data = try? Data(contentsOf: stateURL),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return ([:], []) }
        return (obj, ((obj["alerts"] as? [[String: Any]]) ?? []).compactMap(AgentAlert.init(json:)))
    }

    static func now() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: Date())
    }

    /// Sama dengan agents.merge: (pane, jenis) yang sama → peringatan yang sama; baru → `fresh`; hilang → dihapus.
    static func merge(_ prev: [AgentAlert], _ found: [Found], kinds: [String], now: String = now()) -> (alerts: [AgentAlert], fresh: [AgentAlert]) {
        let old = Dictionary(prev.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [AgentAlert] = [], fresh: [AgentAlert] = [], seen = Set<String>()
        for f in found where kinds.contains(f.dialog.kind) {
            let k = key(f.pane, f.dialog.kind)
            guard seen.insert(k).inserted else { continue }
            let o = old[k]
            let a = AgentAlert(id: o?.id ?? String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)),
                               pane: f.pane, agent: f.agent, workspace: f.workspace, tab: f.tab, cwd: f.cwd,
                               kind: f.dialog.kind, title: f.dialog.title, snippet: f.dialog.snippet,
                               since: o?.since ?? now, dismissed: o?.dismissed ?? false)
            if o == nil { fresh.append(a) }
            out.append(a)
        }
        return (out, fresh)
    }

    static func write(_ alerts: [AgentAlert], problem: String? = nil) {
        let (raw, prev) = readState()
        let prevProblem = raw["problem"] as? String
        if prev == alerts && raw["source"] as? String == "herdr" && prevProblem == problem { return }
        var obj: [String: Any] = ["version": 1, "updatedAt": now(), "source": "herdr", "alerts": alerts.map(\.json)]
        obj["problem"] = problem ?? NSNull()
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }
}

// MARK: - Watcher + panel

@MainActor
final class AgentAttentionWatcher: ObservableObject {
    static let shared = AgentAttentionWatcher()

    @Published private(set) var alerts: [AgentAlert] = []
    @Published var message: String?
    var openHerdr: () -> Void = {}

    private var timer: Timer?
    private var interval: TimeInterval = 0
    private var inFlight = false
    private var panel: AuditDetailPanel?
    private let queue = DispatchQueue(label: "deskwidgets.agents")

    var visible: [AgentAlert] { alerts.filter { !$0.dismissed } }

    func start() {
        let s = AgentAttention.settings()
        if timer != nil && s.interval == interval { return }
        timer?.invalidate()
        interval = s.interval
        timer = Timer.scheduledTimer(withTimeInterval: s.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.poll() }
    }

    /// Berhenti memindai dan tutup panel (profil tanpa agent).
    func stop() {
        guard timer != nil else { return }
        timer?.invalidate(); timer = nil
        interval = 0
        update([])
    }

    func poll() {
        guard timer != nil, !inFlight else { return }
        let s = AgentAttention.settings()
        if s.interval != interval { start() }
        guard s.enabled else { update([]); return }
        inFlight = true
        let c = AppConfig.shared.value
        queue.async {
            let found = AgentAttention.scan(c)
            var fresh: [AgentAlert] = []
            let list: [AgentAlert]
            if let found {
                let m = AgentAttention.merge(AgentAttention.readState().alerts, found, kinds: s.kinds)
                AgentAttention.write(m.alerts)
                list = m.alerts
                fresh = m.fresh
            } else {
                list = AgentAttention.readState().alerts     // herdr tidak bisa ditanya: tampilkan yang tersimpan
            }
            Task { @MainActor in
                self.inFlight = false
                if s.notify { fresh.prefix(3).forEach(self.notify) }
                self.update(list)
            }
        }
    }

    private func update(_ list: [AgentAlert]) {
        if list != alerts {
            alerts = list
            DebugLog.write("agents: \(list.map { "\($0.pane) \($0.kind)\($0.dismissed ? " (abaikan)" : "")" })")
        }
        if visible.isEmpty { hide() } else { show() }
    }

    private func notify(_ a: AgentAlert) {
        let c = UNMutableNotificationContent()
        let titles = ["trust": "Agent tanya: percayai folder ini?", "permission": "Agent butuh izin", "choice": "Agent bertanya"]
        c.title = titles[a.kind] ?? "Agent menunggu kamu"
        c.body = ([a.agent + (a.whereText.isEmpty ? "" : " (\(a.whereText))")] + a.snippet.prefix(1)).joined(separator: " — ")
        c.userInfo = ["agentAlert": a.id]
        let req = UNNotificationRequest(identifier: "desk-widgets-agent-\(a.id)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in DebugLog.write("agent notification err=\(String(describing: err))") }
    }

    func dismiss(_ a: AgentAlert) {
        var list = AgentAttention.readState().alerts
        if !list.contains(where: { $0.id == a.id }) { list = alerts }
        for i in list.indices where list[i].id == a.id { list[i].dismissed = true }
        AgentAttention.write(list)
        update(list)
    }

    /// Fokus pane di herdr (bukan mengetik) + jendela Terminal herdr ke depan. Gagal → perintah disalin.
    func open(_ a: AgentAlert) {
        let c = AppConfig.shared.value
        message = nil
        queue.async {
            let r = ProcRunner.run(AgentAttention.herdrCommand(["agent", "focus", a.pane], c), timeout: 8)
            let err = r.status == 0 ? nil : ProcRunner.errorMessage(r, tool: "herdr")
            Task { @MainActor in
                DebugLog.write("agent open \(a.pane) err=\(err ?? "-")")
                if let err {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(a.openCommand, forType: .string)
                    self.message = "Gagal membuka (\(err)). Perintah disalin: \(a.openCommand)"
                } else {
                    self.openHerdr()
                }
            }
        }
    }

    /// Hanya untuk render offscreen (--render-screenshots --agents): isi daftar tanpa memindai / panel.
    func preview(_ list: [AgentAlert]) { alerts = list }

    /// Klik notifikasi: tampilkan panel lagi.
    func showFromNotification() {
        if !visible.isEmpty { show() }
    }

    // MARK: Panel mengambang (kanan atas)

    private func show() {
        let host: NSHostingView<ThemedRoot<AgentAttentionCard>>
        if let p = panel, let h = p.contentView as? NSHostingView<ThemedRoot<AgentAttentionCard>> {
            host = h
        } else {
            host = NSHostingView(rootView: ThemedRoot(content: AgentAttentionCard()))
            let p = AuditDetailPanel(size: host.fittingSize, nonActivating: true)
            p.closesOnResignKey = false
            p.level = .floating
            p.contentView = host
            p.onClose = { [weak self] in self?.hide() }
            panel = p
        }
        guard let p = panel else { return }
        p.appearance = NSAppearance(named: ThemeManager.shared.kind == .anime ? .darkAqua : .aqua)
        let size = host.fittingSize
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let origin = NSPoint(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 16)
        if !p.isVisible || p.frame.size != size {
            p.setFrame(NSRect(origin: p.isVisible ? NSPoint(x: p.frame.minX, y: p.frame.maxY - size.height) : origin, size: size), display: true)
        }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func hide() { panel?.orderOut(nil) }
}

struct AgentAttentionCard: View {
    @Environment(\.palette) var p
    @ObservedObject var w = AgentAttentionWatcher.shared

    static let width: CGFloat = 400

    var body: some View {
        Group {
            if w.visible.isEmpty { Color.clear.frame(height: 1) } else if p.isComic { comic } else { classic }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.shadowPad)
    }

    var heading: String { w.visible.count > 1 ? "\(w.visible.count) agent butuh kamu" : "Agent butuh kamu" }

    // MARK: Klasik (Pastel / Anime)

    var classic: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "person.wave.2.fill").foregroundStyle(p.accent)
                Text(heading).font(Theme.font(15, .heavy)).foregroundStyle(p.ink)
                Spacer(minLength: 4)
            }
            ForEach(w.visible) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: a.icon).foregroundStyle(p.accent).font(.system(size: 12))
                        Text(a.agent).font(Theme.font(13, .heavy)).foregroundStyle(p.ink).lineLimit(1)
                        Text(a.kindLabel).font(Theme.font(10, .bold)).foregroundStyle(p.ink)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(p.soft))
                        Spacer(minLength: 0)
                    }
                    Text([a.whereText, a.pane].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(p.inkSoft)
                    if !a.snippet.isEmpty {
                        Text(a.snippet.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.ink)
                            .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.rowFill))
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button("Abaikan") { w.dismiss(a) }
                            .buttonStyle(PillButtonStyle(fill: p.soft)).pointingHand()
                            .help("Sembunyikan sampai jenis dialognya berubah (agent tetap menunggu)")
                        Button(action: { w.open(a) }) { Label("Buka pane", systemImage: "terminal") }
                            .buttonStyle(PillButtonStyle(fill: p.soft, selected: true)).pointingHand()
                            .help(a.openCommand)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.soft.opacity(0.6)))
            }
            if let m = w.message {
                Text(m).font(Theme.font(10.5, .semibold)).foregroundStyle(Color(hex: 0xFF7A8A)).fixedSize(horizontal: false, vertical: true)
            }
            Text("Jawab di terminal agent itu. DeskWidgets tidak menjawab untukmu.")
                .font(Theme.font(10)).foregroundStyle(p.inkSoft)
        }
        .padding(14)
        .background(ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(p.isAnime ? Color(hex: 0x241B45, alpha: 0.95) : Color.white.opacity(0.98))
        })
        .overlay(shape.strokeBorder(p.accent.opacity(0.8), lineWidth: 2))
        .shadow(color: p.shadow.opacity(2), radius: 16, x: 0, y: 6)
    }

    // MARK: Komik

    var comic: some View {
        VStack(alignment: .leading, spacing: 8) {
            CaptionBox(text: heading.uppercased() + "!", color: Comic.yellow, size: 15)
            ForEach(w.visible) { a in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(a.agent).font(Comic.title(14)).foregroundStyle(Comic.ink).lineLimit(1)
                        Text(a.kindLabel.uppercased()).font(Comic.bold(10)).foregroundStyle(Comic.ink)
                            .padding(.horizontal, 5).background(Comic.cyan.opacity(0.5))
                            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.3))
                        Spacer(minLength: 0)
                    }
                    Text([a.whereText, a.pane].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Comic.ink.opacity(0.65))
                    if !a.snippet.isEmpty {
                        Text(a.snippet.joined(separator: "\n"))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Comic.ink)
                            .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                    }
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        Button("ABAIKAN") { w.dismiss(a) }
                            .buttonStyle(StickerButtonStyle(fill: .white, size: 12, tilt: 1)).pointingHand()
                        Button("BUKA PANE") { w.open(a) }
                            .buttonStyle(StickerButtonStyle(fill: Comic.red, text: .white, size: 12, tilt: -1)).pointingHand()
                    }
                }
                .padding(8)
                .background(Color.white.opacity(0.7))
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
            }
            if let m = w.message {
                Text(m.uppercased()).font(Comic.bold(10)).foregroundStyle(Comic.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(ZStack { Comic.paper; Halftone() })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: 6, y: 6))
    }
}
