import SwiftUI
import AppKit
import UserNotifications

// MARK: - Balasan PM untuk prompt yang dikirim dari widget Prompt Audit
//
// Setelah prompt terkirim, sesi PM dipantau (hanya selama menunggu, tiap 2 dtk, maks. 30 mnt) lewat backend terminal:
// status agent (working → idle/done) + layar terbaru (herdr `pane read --source recent-unwrapped`, tmux `capture-pane`).
// Backend yang tidak bisa membaca layar (Terminal.app/iTerm2): balasan datang dari `deskctl reply "<teks>" [--item id]`
// (pm-messages.json, kind "reply"); balasan lewat deskctl juga diterima di backend lain.
// Teks balasan = blok "⏺ …" milik asisten setelah baris prompt yang dikirim, tanpa tool call,
// keluaran tool (⎿), spinner, dan kotak input. Layar Claude Code hanya menampilkan ±1 layar, jadi blok
// yang sudah tergulir keluar dikumpulkan dari pembacaan sebelumnya.

enum PMReplyParser {
    struct Result: Equatable {
        var promptFound: Bool
        var blocks: [String]
        /// Ada prompt pengguna lain setelah prompt kita (balasan kita sudah lewat).
        var otherPromptAfter: Bool
        /// Penanda akhir giliran Claude Code setelah blok jawaban (mis. "✻ Worked for 12s",
        /// "✻ Waiting for 1 background agent to finish") atau prompt lain.
        var turnEnded = false
        var text: String { blocks.joined(separator: "\n\n") }
    }

    static let spinnerChars: Set<Character> = ["✻", "✳", "✶", "✢", "✽", "·", "*", "✺", "✹", "✷"]

    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func isUserPrompt(_ line: String) -> Bool {
        (line.hasPrefix("❯ ") || line.hasPrefix("> ")) && line.count > 2
    }

    static func isToolHeader(_ s: String) -> Bool {
        if s.range(of: #"^[A-Za-z_][\w.\-:]*\("#, options: .regularExpression) != nil { return true }
        if s.hasPrefix("Background command") || s.contains("(ctrl+o to expand)") || s.contains("ctrl+b to run") { return true }
        return s.range(of: #"^(Ran|Read|Reading|Searched|Searching|Listed|Listing|Wrote|Writing|Edited|Editing|Updated|Called|Fetched|Running|Found) \d+ "#,
                       options: .regularExpression) != nil
    }

    /// Baris status Claude Code di kolom 0: "✽ Whirlpooling… (18s · …)" (aktif) atau "✻ Worked for 12s" (selesai).
    static func isStatusLine(_ line: String) -> Bool {
        guard let c = line.first, spinnerChars.contains(c) else { return false }
        return line.dropFirst().hasPrefix(" ")
    }
    /// Baris status yang masih berjalan (spinner dengan "…").
    static func isActiveSpinner(_ line: String) -> Bool {
        isStatusLine(line) && (line.contains("…") || line.contains("esc to interrupt"))
    }

    /// Mode "kepala layar": prompt kita sudah tergulir ke atas; ambil blok dari atas layar sampai prompt
    /// pengguna pertama. `orphan` = baris lanjutan di paling atas yang header "⏺"-nya sudah tergulir.
    static func parseHead(_ screen: String) -> (blocks: [String], orphan: String?, turnEnded: Bool) {
        let lines = cutInputBox(screen)
        let end = lines.firstIndex(where: isUserPrompt) ?? lines.count
        var orphanLines: [String] = []
        var i = 0
        while i < end, !lines[i].hasPrefix("⏺"), !isStatusLine(lines[i]), !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("⎿") {
            orphanLines.append(lines[i].hasPrefix("  ") ? String(lines[i].dropFirst(2)) : lines[i]); i += 1
        }
        let r = collect(Array(lines[i..<end]), stopAtPrompt: false)
        let o = orphanLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (r.blocks, o.isEmpty ? nil : o, r.turnEnded || end < lines.count)
    }

    static func cutInputBox(_ screen: String) -> [String] {
        var lines = screen.components(separatedBy: "\n").map { l -> String in
            var s = l
            while s.last == " " || s.last == "\r" { s.removeLast() }
            return s
        }
        if let j = lines.indices.reversed().first(where: { i in
            i > 0 && lines[i].hasPrefix("❯") && lines[i - 1].hasPrefix("──")
        }) {
            lines = Array(lines[..<(j - 1)])
        }
        return lines
    }

    /// Kumpulkan blok teks "⏺ …" dari `lines` (tanpa tool call, keluaran ⎿, baris status).
    static func collect(_ lines: [String], stopAtPrompt: Bool) -> (blocks: [String], otherPrompt: Bool, turnEnded: Bool) {
        var blocks: [String] = []
        var cur: [String]?
        var otherPrompt = false, ended = false
        func flush() {
            if let c = cur {
                var t = c
                while t.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { t.removeLast() }
                let s = t.joined(separator: "\n")
                if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(s) }
            }
            cur = nil
        }
        for line in lines {
            if isUserPrompt(line) {
                flush()
                if stopAtPrompt { otherPrompt = true; ended = true; break }
                blocks = []; ended = false; continue        // tanpa prompt kita: ambil setelah prompt terakhir
            }
            if line.hasPrefix("⏺") {
                flush()
                ended = false
                let content = line.dropFirst().trimmingCharacters(in: .whitespaces)
                cur = isToolHeader(content) ? nil : [content]
                continue
            }
            if isStatusLine(line) {
                flush()
                if !isActiveSpinner(line) && !blocks.isEmpty { ended = true }
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // "⎿" selalu keluaran tool: blok "⏺ …" di atasnya adalah header tool (mis. "Starting … · 3s"), buang.
            if trimmed.hasPrefix("⎿") { cur = nil; continue }
            let lead = line.prefix { $0 == " " }.count
            if lead > 30 { continue }                     // pemberitahuan rata kanan ("✔ Update installed …")
            guard cur != nil else { continue }
            cur?.append(line.hasPrefix("  ") ? String(line.dropFirst(2)) : line)
        }
        flush()
        return (blocks, otherPrompt, ended)
    }

    static func parse(_ screen: String, message: String) -> Result {
        let lines = cutInputBox(screen)
        let key = String(normalize(message.components(separatedBy: "\n").first ?? message).prefix(40))
        var promptIdx: Int?
        for i in lines.indices.reversed() where isUserPrompt(lines[i]) {
            var joined = String(lines[i].dropFirst(2))
            var k = i + 1
            while k < lines.count, k < i + 6, lines[k].hasPrefix("  "), !lines[k].hasPrefix("⏺") {
                joined += " " + lines[k]; k += 1
            }
            if !key.isEmpty && normalize(joined).contains(key) { promptIdx = i; break }
        }
        let start: Int
        if let p = promptIdx {
            start = p + 1
        } else if let last = lines.indices.reversed().first(where: { isUserPrompt(lines[$0]) }) {
            start = last + 1
        } else {
            start = 0
        }
        let r = collect(Array(lines[start...]), stopAtPrompt: promptIdx != nil)
        return Result(promptFound: promptIdx != nil, blocks: r.blocks, otherPromptAfter: r.otherPrompt,
                      turnEnded: r.turnEnded)
    }

    /// Gabungkan blok baru ke blok yang sudah terkumpul (blok yang tumbuh saat streaming diganti).
    static func merge(_ old: [String], _ new: [String]) -> [String] {
        var out = old
        for b in new {
            if out.contains(where: { $0 == b || $0.hasPrefix(b) }) { continue }
            if let last = out.last, b.hasPrefix(last) { out[out.count - 1] = b; continue }
            out.append(b)
        }
        return out
    }

    /// Potongan 1–2 baris untuk notifikasi.
    static func snippet(_ text: String, max: Int = 140) -> String {
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.allSatisfy { "─┌┐└┘├┤┬┴┼│═".contains($0) } }
        let s = lines.prefix(2).joined(separator: " · ")
        return s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }
}

/// Memantau pane PM untuk satu prompt yang baru terkirim.
@MainActor
final class PromptReplyWatcher {
    struct Job {
        var entryID: UUID
        var message: String
        var item: String?
        var started = Date()
        var sawWorking = false
        var promptSeen = false
        var blocks: [String] = []
        var lastChange = Date()
        /// Pane tujuan prompt (sesi PM yang dipantau); nil = backend widget saat ini.
        var backend: TerminalBackend? = nil
        /// Pane sesi PM tujuan (nil = terminal.target): `deskctl reply` dari pane lain bukan jawaban prompt ini.
        var pane: String? = nil
    }

    static let timeout: TimeInterval = 30 * 60
    static let interval: TimeInterval = 2

    weak var store: PromptStore?
    private(set) var job: Job?
    private var timer: Timer?
    private var inFlight = false
    /// Hanya untuk uji (--debug): baca layar dari file / status palsu, bukan dari backend.
    var fakeScreenPath: String?
    var fakeStatus: String?

    init(store: PromptStore) { self.store = store }

    var isWatching: Bool { job != nil }

    func watch(entryID: UUID, message: String, item: String?, backend: TerminalBackend? = nil, pane: String? = nil) {
        if let old = job { finish(old, state: old.blocks.isEmpty ? "terlewat" : "diterima", notify: false) }
        job = Job(entryID: entryID, message: message, item: item, backend: backend, pane: pane)
        store?.updateEntry(entryID) { $0.replyState = "menunggu" }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        DebugLog.write("reply watch start entry=\(entryID) message=\(message.prefix(60))")
    }

    func stop() {
        timer?.invalidate(); timer = nil
        job = nil
    }

    func poll() {
        guard let j = job, !inFlight, let store else { return }
        if Date().timeIntervalSince(j.started) > Self.timeout {
            finish(j, state: j.blocks.isEmpty ? "timeout" : "diterima", notify: !j.blocks.isEmpty); return
        }
        // Balasan eksplisit dari PM lewat `deskctl reply` (semua backend).
        if let m = deskctlReply(for: j) {
            var done = j
            done.blocks = [m.body.isEmpty ? m.title : m.body]
            consumed.insert(m.id)
            PMMessageStore.shared.markSeen(m.id)
            DebugLog.write("reply via deskctl id=\(m.id)")
            finish(done, state: "diterima", notify: true)
            return
        }
        // Baca pane yang menerima prompt ini, bukan sesi aktif saat ini.
        let backend = j.backend ?? store.backend, fakePath = fakeScreenPath, fakeSt = fakeStatus
        guard backend.canRead || fakePath != nil else { return }      // tunggu `deskctl reply`
        inFlight = true
        DispatchQueue.global(qos: .utility).async {
            var status: String?
            if let fakeSt { status = fakeSt } else { status = try? backend.status().get() }
            var screen: String?
            if let fakePath { screen = try? String(contentsOfFile: fakePath, encoding: .utf8) } else {
                screen = try? backend.read(.recent).get()
            }
            Task { @MainActor in
                self.inFlight = false
                self.handle(status: status, screen: screen)
            }
        }
    }

    private var consumed: Set<String> = []

    /// Pesan `deskctl reply` yang datang setelah prompt terkirim (item sama, atau tanpa item; dari pane yang sama
    /// kalau keduanya tahu pane-nya — balasan sesi PM lain tidak dianggap jawaban prompt ini).
    private func deskctlReply(for j: Job) -> PMMessage? {
        let pane = j.pane
        return PMMessageStore.shared.messages.reversed().first { m in
            m.kind == "reply" && !consumed.contains(m.id) && m.at >= j.started.addingTimeInterval(-2)
                && (m.item == nil || m.item == j.item)
                && (pane == nil || m.origin == nil || m.origin?.pane == pane)
        }
    }

    /// Balasan dianggap selesai kalau: ada penanda akhir giliran setelah blok jawaban, ada prompt lain sesudahnya,
    /// isi tidak berubah ±20 dtk, atau PM idle. Status agent PM saja tidak cukup (PM bisa tetap "working"
    /// karena agent lain di background). Isi diperbarui bertahap selama masih berubah.
    private func handle(status: String?, screen: String?) {
        guard var j = job else { return }
        if status == "working" { j.sawWorking = true }
        var ended = false
        if let screen {
            let before = j.blocks
            let r = PMReplyParser.parse(screen, message: j.message)
            if r.promptFound {
                j.promptSeen = true
                j.blocks = r.blocks
                ended = r.turnEnded || r.otherPromptAfter
            } else if j.promptSeen {
                // Prompt kita sudah tergulir: lanjutan jawaban ada di atas layar sampai prompt pengguna berikutnya.
                let h = PMReplyParser.parseHead(screen)
                var merged = j.blocks
                if let o = h.orphan, !merged.isEmpty, !merged.contains(where: { $0.contains(o) }) {
                    merged[merged.count - 1] += "\n" + o
                }
                j.blocks = PMReplyParser.merge(merged, h.blocks)
                ended = h.turnEnded
            }
            if j.blocks != before { j.lastChange = Date() }
        }
        job = j
        let text = j.blocks.joined(separator: "\n\n")
        store?.updateEntry(j.entryID) { e in
            if !text.isEmpty { e.reply = text }
            e.replyComplete = j.promptSeen
        }
        guard !j.blocks.isEmpty else { return }
        let idle = status == "idle" || status == "done"
        let stable = Date().timeIntervalSince(j.lastChange) >= 20
        let waited = Date().timeIntervalSince(j.started)
        if ended || stable || (idle && (j.sawWorking || waited > 8)) {
            DebugLog.write("reply done ended=\(ended) stable=\(stable) idle=\(idle)")
            finish(j, state: "diterima", notify: true)
        }
    }

    private func finish(_ j: Job, state: String, notify: Bool) {
        timer?.invalidate(); timer = nil
        job = nil
        let text = j.blocks.joined(separator: "\n\n")
        store?.updateEntry(j.entryID) { e in
            e.replyState = state
            if !text.isEmpty { e.reply = text; e.replyAt = Date() }
        }
        DebugLog.write("reply finish entry=\(j.entryID) state=\(state) promptSeen=\(j.promptSeen) chars=\(text.count)")
        guard notify, !text.isEmpty else { return }
        let c = UNMutableNotificationContent()
        let ask = ReplyChoices.isQuestion(text)
        c.title = "Balasan PM · " + (j.item.map { "#\($0)" } ?? "Umum") + (ask ? " · butuh jawaban" : "")
        c.body = PMReplyParser.snippet(text)
        if ask { c.userInfo["focusReply"] = true }
        c.userInfo["promptReply"] = j.entryID.uuidString
        let req = UNNotificationRequest(identifier: "desk-widgets-reply-\(j.entryID.uuidString)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in
            DebugLog.write("reply notification err=\(String(describing: err))")
        }
    }
}

// MARK: - Popup balasan penuh

// MARK: - Pilihan di balasan PM (teks biasa)

/// Mendeteksi daftar pilihan bernomor/berpoin di akhir balasan ("Pilihannya: 1. … 2. … Mau yang mana?").
enum ReplyChoices {
    struct Choice: Hashable { let label: String; let send: String }

    static let cue = try! NSRegularExpression(pattern: #"(pilihan|opsi|mau yang mana|pilih|which|options?)"#, options: [.caseInsensitive])
    static let numbered = try! NSRegularExpression(pattern: #"^\s*(\d{1,2})[.)]\s+(.+)$"#)
    static let bullet = try! NSRegularExpression(pattern: #"^\s*[-•*]\s+\*\*(.+?)\*\*(.*)$"#)

    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    /// Judul singkat: teks sebelum ". ", " (", ":", " — "; tanpa **; maks. 48 karakter.
    static func title(_ raw: String) -> String {
        var t = raw.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        for sep in [". ", " (", ": ", " — ", " – ", " - "] {
            if let r = t.range(of: sep), t.distance(from: t.startIndex, to: r.lowerBound) >= 3 { t = String(t[..<r.lowerBound]) }
        }
        if t.hasSuffix(".") { t.removeLast() }
        return t.count > 48 ? String(t.prefix(47)) + "…" : t
    }

    static func parse(_ text: String) -> [Choice] {
        let lines = text.components(separatedBy: "\n")
        let from = max(0, lines.count - 40)
        var blocks: [(start: Int, end: Int, items: [Choice])] = []
        var cur: (start: Int, end: Int, items: [Choice])?
        for i in from..<lines.count {
            let l = lines[i]
            if let g = groups(numbered, l), let n = Int(g[0]) {
                let t = title(g[1])
                let c = Choice(label: "\(n). \(t)", send: "\(n) — \(t)")
                if cur == nil { cur = (i, i, []) }
                cur!.items.append(c); cur!.end = i
            } else if let g = groups(bullet, l) {
                let t = title(g[0])
                let c = Choice(label: t, send: t)
                if cur == nil { cur = (i, i, []) }
                cur!.items.append(c); cur!.end = i
            } else if cur != nil, l.hasPrefix("  ") || l.hasPrefix("\t"), !l.trimmingCharacters(in: .whitespaces).isEmpty {
                cur!.end = i                                       // baris lanjutan opsi
            } else if let c = cur {
                blocks.append(c); cur = nil
            }
        }
        if let c = cur { blocks.append(c) }
        guard let b = blocks.last(where: { $0.items.count >= 2 }) else { return [] }
        // Harus terlihat seperti pertanyaan: kata kunci di sekitar daftar, atau balasan diakhiri "?".
        let window = lines[max(0, b.start - 3)...min(lines.count - 1, b.end + 4)].joined(separator: " ")
        let hasCue = cue.firstMatch(in: window, range: NSRange(location: 0, length: (window as NSString).length)) != nil
        let endsAsk = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
            .trimmingCharacters(in: .whitespaces).hasSuffix("?") == true
        let tail = lines[(b.end + 1)...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        guard (hasCue || endsAsk) && tail <= 6 else { return [] }
        return b.items
    }

    /// Balasan berisi pertanyaan untuk pengguna (pilihan, atau diakhiri "?").
    static func isQuestion(_ text: String) -> Bool {
        if !parse(text).isEmpty { return true }
        return text.components(separatedBy: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })?
            .trimmingCharacters(in: .whitespaces).hasSuffix("?") == true
    }
}

// MARK: - Popup balasan PM: percakapan + kotak balas

@MainActor
enum PromptReplyPopup {
    private static var panel: AuditDetailPanel?
    weak static var store: PromptStore?

    /// Buka percakapan milik entri `id`. `focusReply`: kotak balas langsung fokus (dari notifikasi "butuh jawaban").
    static func open(_ id: UUID, anchor: NSPoint? = nil, focusReply: Bool = false) {
        guard let store, store.history.contains(where: { $0.id == id }) else { return }
        close()
        AuditDetail.shared.close()
        let root = store.history.first { $0.id == id }?.parent ?? id
        let host = NSHostingView(rootView: ThemedRoot(content: PromptReplyCard(store: store, root: root, focusOnAppear: focusReply)))
        let size = host.fittingSize
        let p = AuditDetailPanel(size: size)
        // Tetap terbuka saat mengirim (fokus bisa berpindah); tutup lewat ✕ / Esc / klik di luar setelah selesai.
        p.appearance = NSAppearance(named: ThemeManager.shared.kind == .anime ? .darkAqua : .aqua)
        p.contentView = host
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        var o: NSPoint
        if let w = store.window, w.isVisible {
            o = NSPoint(x: w.frame.midX - size.width / 2, y: w.frame.maxY - 40)
        } else {
            let a = anchor ?? NSPoint(x: vf.midX, y: vf.midY)
            o = NSPoint(x: a.x - size.width / 2, y: a.y - size.height / 2)
        }
        o.x = min(max(o.x, vf.minX), vf.maxX - size.width)
        o.y = min(max(o.y, vf.minY), vf.maxY - size.height)
        p.setFrameOrigin(o)
        p.onClose = { [weak p] in
            guard let p, panel === p else { return }
            close()
        }
        panel = p
        store.highlightReply = id
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        DebugLog.write("reply popup open \(id) root=\(root) focus=\(focusReply) frame=\(NSStringFromRect(p.frame))")
    }

    static func close() {
        guard let p = panel else { return }
        panel = nil
        p.onClose = nil
        p.orderOut(nil)
        if store?.highlightReply != nil { store?.highlightReply = nil }
    }

    static var frame: NSRect? { panel?.frame }

    /// Klik notifikasi: tampilkan widget Prompt Audit dan buka balasannya.
    static func showFromNotification(_ idString: String, focusReply: Bool = false) {
        guard let id = UUID(uuidString: idString), let store else { return }
        store.window?.orderFrontRegardless()
        open(id, focusReply: focusReply)
    }
}

struct PromptReplyCard: View {
    @Environment(\.palette) var p
    @ObservedObject var store: PromptStore
    @ObservedObject var pmSessions = PMSessionStore.shared
    let root: UUID
    var focusOnAppear = false
    @State private var copied = false
    @State private var draft = ""
    @FocusState private var replyFocused: Bool

    static let width: CGFloat = 500
    var thread: [PromptHistoryEntry] { store.thread(of: root) }
    var last: PromptHistoryEntry? { thread.last }
    var item: String? { thread.first?.item }

    static func looksTabular(_ s: String) -> Bool { s.contains("│") || s.contains("┌") || s.contains("├") }

    var body: some View {
        Group {
            if !thread.isEmpty {
                if p.isComic { comic } else { classic }
            } else {
                Text("Riwayat sudah tidak ada").padding(20)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.shadowPad)
        .onAppear { if focusOnAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { replyFocused = true } } }
    }

    // MARK: Data

    var headerText: String { item.map { "#\($0)" } ?? "Umum" }

    func replyText(_ e: PromptHistoryEntry) -> String {
        e.reply ?? (e.replyState == "menunggu" ? "Menunggu balasan PM…" : "Belum ada balasan yang terbaca.")
    }

    func replyStatus(_ e: PromptHistoryEntry) -> String {
        var s: String
        switch e.replyState {
        case "menunggu": s = "menunggu balasan…"
        case "diterima": s = "dibalas" + (e.replyAt.map { " \(PromptStore.timeFmt.string(from: $0))" } ?? "")
        case "timeout": s = "tidak ada balasan (30 mnt)"
        case "terlewat": s = "pemantauan dihentikan"
        default: s = e.status == "dry-run" ? "dry-run (tidak dikirim)" : ""
        }
        if e.reply != nil && e.replyComplete == false { s += s.isEmpty ? "mungkin terpotong" : " · mungkin terpotong" }
        return s
    }

    var choices: [ReplyChoices.Choice] { last?.reply.map(ReplyChoices.parse) ?? [] }

    /// Kabar PM (`deskctl notify`) untuk item yang sama sejak percakapan dimulai.
    var related: [PMMessage] {
        guard let item, let start = thread.first?.date else { return [] }
        return PMMessageStore.shared.messages.filter { $0.item == item && $0.at >= start }.sorted { $0.at < $1.at }
    }

    @ViewBuilder
    var relatedSection: some View {
        if !related.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(related) { m in PMMessageBubble(m: m) }
            }
            .onAppear { related.forEach { PMMessageStore.shared.markSeen($0.id) } }
        }
    }
    static let generic = ["Ya", "Tidak", "Lanjut"]

    var busy: Bool { store.sending }
    /// Status pengiriman balasan dari popup ini.
    var pendingLine: (String, Bool)? {
        if let pend = store.pending, pend.parent == root {
            switch pend.phase {
            case .checking: return ("Memeriksa terminal PM…", false)
            case .waiting: return ("Terminal PM sedang diketik — menunggu kotak input kosong…", false)
            case .confirm(let why): return ("Tidak bisa cek terminal PM (\(why)). Kirim tetap?", true)
            }
        }
        if store.sending { return ("Mengirim…", false) }
        if let f = store.feedback, !f.ok { return (f.message, true) }
        return nil
    }

    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        store.sendReply(t, item: item, thread: root)
        if text == draft { draft = "" }
    }

    private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last?.reply ?? "", forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }

    static func estimatedHeight(_ t: String, tabular: Bool) -> CGFloat {
        let perLine: Double = tabular ? 1000 : 62
        let rows = t.components(separatedBy: "\n").reduce(0.0) { $0 + max(1, ceil(Double($1.count) / perLine)) }
        return CGFloat(rows) * (tabular ? 14 : 17) + 10
    }

    /// Tinggi area percakapan: sesuai isi, maks. 380 (sisanya di-scroll, mulai dari pesan terbaru).
    var threadHeight: CGFloat {
        let h = thread.reduce(CGFloat(0)) { acc, e in
            acc + 44 + Self.segments(replyText(e)).reduce(CGFloat(0)) { $0 + Self.estimatedHeight($1.text, tabular: $1.table) }
        }
        return min(380, max(90, h))
    }

    /// Potong balasan jadi bagian tabel (garis kotak) dan teks biasa.
    static func segments(_ t: String) -> [(table: Bool, text: String)] {
        var out: [(Bool, String)] = []
        for l in t.components(separatedBy: "\n") {
            let isTable = l.trimmingCharacters(in: .whitespaces).first.map { "│┌├└┬┴┼─╭╰".contains($0) } ?? false
            if let last = out.last, last.0 == isTable { out[out.count - 1].1 += "\n" + l } else { out.append((isTable, l)) }
        }
        return out.map { ($0.0, $0.1) }
    }

    /// Tabel: monospace dengan scroll mendatar; teks biasa: dibungkus penuh (tidak terpotong).
    @ViewBuilder
    func replyTextView(_ e: PromptHistoryEntry, font: Font, color: Color) -> some View {
        let segs = Self.segments(replyText(e))
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(segs.enumerated()), id: \.offset) { _, seg in
                if seg.table {
                    ScrollView(.horizontal) {
                        Text(seg.text).font(.system(size: 10, design: .monospaced)).foregroundStyle(color)
                            .textSelection(.enabled).fixedSize()
                    }
                    .scrollIndicators(.never)
                } else {
                    Text(seg.text.trimmingCharacters(in: .newlines)).font(font).foregroundStyle(color).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Klasik

    var classic: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Balasan PM").font(Theme.font(15, .heavy)).foregroundStyle(p.accent)
                Text(headerText).font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft)
                Spacer(minLength: 4)
                if last?.reply != nil {
                    Button(action: copyLast) { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(.plain).foregroundStyle(p.inkSoft).help("Salin balasan terakhir")
                }
                Button(action: { PromptReplyPopup.close() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(p.soft))
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Tutup (Esc)")
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(thread) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(PromptStore.timeFmt.string(from: e.date)).font(Theme.font(9.5, .bold)).foregroundStyle(p.inkSoft)
                                Text(e.text.isEmpty ? "(gambar)" : e.text).font(Theme.font(12, .semibold)).foregroundStyle(p.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.accent.opacity(p.isAnime ? 0.3 : 0.15)))
                            replyTextView(e, font: Theme.font(12), color: p.ink)
                                .padding(.horizontal, 4)
                            Text(replyStatus(e)).font(Theme.font(9.5, .semibold)).foregroundStyle(p.inkSoft)
                        }
                    }
                }
                .padding(8)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: threadHeight)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.rowFill))
            relatedSection
            quickRow
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Balas PM…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($replyFocused)
                    .textFieldStyle(.plain).font(Theme.font(12.5)).foregroundStyle(p.ink)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.notesFill))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line.opacity(0.7), lineWidth: 1))
                Button(action: { send(draft) }) { Text(busy ? "Mengirim…" : "Kirim ⌘↩") }
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: !draft.isEmpty && !busy))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    .help("Kirim ke PM (cek kotak input terminal dulu); awalan [Widget Audit \(headerText)]")
            }
            Text(store.replyLabel(item: item, thread: root)).font(Theme.font(9.5, .semibold)).foregroundStyle(p.inkSoft)
                .help("Tab tujuan balasan ini")
            statusRow
        }
        .padding(16)
        .background(ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(p.isAnime ? Color(hex: 0x241B45, alpha: 0.95) : Color.white.opacity(0.98))
        })
        .overlay(shape.strokeBorder(p.isAnime ? p.cardStroke : p.accent.opacity(0.45), lineWidth: 1.5))
        .shadow(color: p.shadow.opacity(1.6), radius: 12, x: 0, y: 5)
    }

    /// Tombol cepat: pilihan dari balasan terakhir + Ya / Tidak / Lanjut. Klik = langsung kirim teksnya.
    @ViewBuilder
    var quickRow: some View {
        FlowRow(spacing: 5) {
            ForEach(choices, id: \.self) { c in
                Button(c.label) { send(c.send) }
                    .buttonStyle(.plain)
                    .modifier(QuickLook(strong: true))
                    .disabled(busy)
                    .help("Kirim \"\(c.send)\" ke PM")
            }
            ForEach(Self.generic, id: \.self) { g in
                Button(g) { send(g) }
                    .buttonStyle(.plain)
                    .modifier(QuickLook(strong: false))
                    .disabled(busy)
                    .help("Kirim \"\(g)\" ke PM")
            }
        }
    }

    @ViewBuilder
    var statusRow: some View {
        if let (msg, warn) = pendingLine {
            HStack(spacing: 6) {
                Text(msg).font(p.isComic ? Comic.bold(11) : Theme.font(10, .semibold))
                    .foregroundStyle(warn ? (p.isComic ? Comic.red : Color(hex: 0xFF7A8A)) : (p.isComic ? Comic.ink : p.inkSoft))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let pend = store.pending, pend.parent == root, pend.phase != .checking {
                    Button(store.forceArmed ? "Ya, kirim" : "Kirim tetap") { store.forceSend() }.buttonStyle(.plain)
                        .modifier(QuickLook(strong: store.forceArmed))
                    Button("Batal") { store.cancelPending() }.buttonStyle(.plain).modifier(QuickLook(strong: false))
                }
            }
        }
    }

    // MARK: Komik

    var comic: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                CaptionBox(text: "Balasan PM!", color: Comic.cyan, size: 15)
                Text(headerText.uppercased()).font(Comic.title(12)).foregroundStyle(Comic.ink.opacity(0.75))
                Spacer(minLength: 4)
                if last?.reply != nil {
                    Button(copied ? "TERSALIN ✓" : "SALIN") { copyLast() }
                        .buttonStyle(StickerButtonStyle(fill: Comic.yellow, size: 12, tilt: 1))
                }
                Button(action: { PromptReplyPopup.close() }) { Text("✕") }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 13, tilt: 0))
                    .keyboardShortcut(.cancelAction).help("Tutup (Esc)")
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(thread) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(PromptStore.timeFmt.string(from: e.date)).font(Comic.title(11)).foregroundStyle(Comic.ink)
                                Text(e.text.isEmpty ? "(gambar)" : e.text).font(Comic.handBold(12)).foregroundStyle(Comic.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Comic.yellow)
                            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                            replyTextView(e, font: Comic.hand(12), color: Comic.ink)
                                .padding(.horizontal, 3)
                            Text(replyStatus(e).uppercased()).font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.6))
                        }
                    }
                }
                .padding(8)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: threadHeight)
            .background(Color.white)
            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
            relatedSection
            quickRow
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Balas PM…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($replyFocused)
                    .textFieldStyle(.plain).font(Comic.hand(13)).foregroundStyle(Comic.ink)
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
                Button(action: { send(draft) }) { Text(busy ? "KIRIM…" : "KIRIM! ⌘↩") }
                    .buttonStyle(StickerButtonStyle(fill: draft.isEmpty || busy ? .white : Comic.red,
                                                    text: draft.isEmpty || busy ? Comic.ink.opacity(0.5) : .white, size: 13, tilt: -2))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
            Text(store.replyLabel(item: item, thread: root)).font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.7))
                .help("Tab tujuan balasan ini")
            statusRow
        }
        .padding(14)
        .background(ZStack { Comic.paper; Halftone() })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: 6, y: 6))
    }
}

/// Tombol cepat di popup balasan (pilihan = menonjol, umum = biasa).
private struct QuickLook: ViewModifier {
    @Environment(\.palette) private var p
    var strong: Bool
    func body(content: Content) -> some View {
        if p.isComic {
            content.font(Comic.title(12)).foregroundStyle(strong ? .white : Comic.ink)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(strong ? Comic.red : Comic.yellow)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.8))
                .pointingHand()
        } else {
            content.font(Theme.font(11, .bold)).foregroundStyle(strong ? Color.white : p.ink)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(strong ? p.accent : p.chipFill))
                .pointingHand()
        }
    }
}
