import SwiftUI
import AppKit

// MARK: - Popup detail tugas audit
//
// Dibuka dari baris Audit UI atau acara [Audit]/[Review]/[Revisi] di Jadwal. Ditampilkan di NSPanel
// borderless terpisah (bukan popover SwiftUI) supaya andal untuk jendela widget di level desktop dan
// bisa keluar dari batas kartu Jadwal yang pendek. Tutup: klik di luar (panel kehilangan key), Esc, atau ✕.
// Hanya baca: status tetap diatur PM lewat deskctl. Tombol aksi (Lanjutkan, Tandai menunggu PR) hanya mengisi
// kotak Prompt Audit untuk PM, tidak mengirim dan tidak menulis audit.json.

/// Panel tanpa bingkai yang menutup diri saat kehilangan fokus atau Esc ditekan.
final class AuditDetailPanel: NSPanel {
    var onClose: (() -> Void)?
    /// false = tetap terbuka walau fokus pindah (popup dialog PM).
    var closesOnResignKey = true

    /// `nonActivating`: tidak merebut fokus dari aplikasi lain (jadi key hanya saat kotak teks diklik).
    init(size: NSSize, nonActivating: Bool = false) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: nonActivating ? [.borderless, .nonactivatingPanel] : [.borderless],
                   backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = nonActivating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onClose?() }
    /// ⌘X/⌘C/⌘V/⌘A/⌘Z di kotak balasan (app tanpa menu Edit, lihat EditKeys.swift).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || EditKeys.perform(event, in: self)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }
    override func resignKey() {
        super.resignKey()
        guard closesOnResignKey else { return }
        DispatchQueue.main.async { [weak self] in self?.onClose?() }
    }
}

@MainActor
final class AuditDetail {
    static let shared = AuditDetail()

    private(set) var audit: AuditStore?
    private(set) var prompt: PromptStore?
    private var panel: AuditDetailPanel?

    /// `prompt` nil di luar profil developer (tidak ada widget Prompt / sesi PM).
    func configure(audit: AuditStore, prompt: PromptStore?) {
        self.audit = audit
        self.prompt = prompt
        AuditDebug.start()
    }

    var isOpen: Bool { panel != nil }

    /// Buka popup untuk tugas `id`. `anchor` (koordinat layar) default: posisi kursor.
    func open(_ id: String, anchor: NSPoint? = nil) {
        guard let audit, audit.items.contains(where: { $0.id == id }) else {
            DebugLog.write("audit detail: id \(id) tidak ada"); return
        }
        close()
        audit.selectedId = id
        let card = AuditDetailCard(audit: audit, id: id, promptAvailable: promptVisible)
        let host = NSHostingView(rootView: ThemedRoot(content: ProfiledRoot(content: card)))
        let size = host.fittingSize
        let p = AuditDetailPanel(size: size)
        p.appearance = NSAppearance(named: ThemeManager.shared.kind == .anime ? .darkAqua : .aqua)
        p.contentView = host
        p.setFrameOrigin(origin(for: size, anchor: anchor ?? NSEvent.mouseLocation))
        p.onClose = { [weak self, weak p] in
            guard let self, let p, self.panel === p else { return }
            self.close()
        }
        panel = p
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        DebugLog.write("audit detail open #\(id) frame=\(NSStringFromRect(p.frame))")
    }

    func close() {
        guard let p = panel else { return }
        panel = nil
        p.onClose = nil
        p.orderOut(nil)
        if let a = audit, a.selectedId != nil { a.selectedId = nil }
        DebugLog.write("audit detail closed")
    }

    var panelFrame: NSRect? { panel?.frame }

    /// Di bawah-kanan kursor; pindah ke atas kalau tidak muat, dan selalu di dalam layar.
    private func origin(for size: NSSize, anchor: NSPoint) -> NSPoint {
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        var x = anchor.x - 60
        var y = anchor.y - size.height + 8          // tepi atas tepat di bawah kursor
        if y < vf.minY { y = anchor.y - 8 }         // tidak muat di bawah → di atas kursor
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY), vf.maxY - size.height)
        return NSPoint(x: x, y: y)
    }

    // MARK: Aksi

    var promptVisible: Bool { prompt?.window?.isVisible == true }

    /// Referensi PR dari teks bebas → kunci "<repo>#<n>". Repo dari prefiks (nama atau label di config.json,
    /// mis. "my-app#739", "app#739", "org/my-app#810"), dari URL GitHub, atau repo default config bila tanpa prefiks.
    nonisolated static func prNumbers(_ pr: String?) -> [String] {
        guard let pr else { return [] }
        var out: [String] = []
        func add(_ k: String) { if !out.contains(k) { out.append(k) } }
        let ns = pr as NSString
        var consumed: [NSRange] = []
        if let urlRe = try? NSRegularExpression(pattern: #"github\.com/([^/\s]+)/([^/\s]+)/pull/(\d{1,7})"#) {
            for m in urlRe.matches(in: pr, range: NSRange(location: 0, length: ns.length)) {
                let full = "\(ns.substring(with: m.range(at: 1)))/\(ns.substring(with: m.range(at: 2)))"
                // Repo dikenal di config (owner + nama sama) → nama pendek; selain itu "owner/nama".
                let repo = RepoConfig.current.repo(full) != nil ? RepoConfig.resolve(full) : full
                add("\(repo)#\(ns.substring(with: m.range(at: 3)))")
                consumed.append(m.range)
            }
        }
        guard let re = try? NSRegularExpression(pattern: #"(?:([A-Za-z][A-Za-z0-9_.-]*(?:/[A-Za-z0-9_.-]+)?)#|#|\b)(\d{1,7})\b"#) else { return out }
        let def = RepoConfig.current.defaultRepo
        for m in re.matches(in: pr, range: NSRange(location: 0, length: ns.length)) {
            if consumed.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
            let n = ns.substring(with: m.range(at: 2))
            let repo = m.range(at: 1).location != NSNotFound ? RepoConfig.resolve(ns.substring(with: m.range(at: 1))) : def
            add("\(repo)#\(n)")
        }
        return out
    }

    /// Pecah kunci "<repo>#<n>" → (repo, nomor); tanpa repo → repo default.
    nonisolated static func prParts(_ key: String) -> (repo: String, number: String) {
        guard let i = key.lastIndex(of: "#") else { return (RepoConfig.current.defaultRepo, key) }
        return (String(key[..<i]), String(key[key.index(after: i)...]))
    }

    /// Label chip selalu menyebut repo: "app #809", "stack #739" (label dari config.json).
    static func prLabel(_ key: String) -> String {
        let (repo, n) = prParts(key)
        return repo.isEmpty ? "#\(n)" : "\(RepoConfig.label(repo)) #\(n)"
    }

    static func prURL(_ key: String) -> URL? {
        let (repo, n) = prParts(key)
        return RepoConfig.prURL(repo: repo, number: n)
    }

    func openPR(_ n: String) {
        guard let u = Self.prURL(n) else { return }
        close()
        NSWorkspace.shared.open(u)
    }

    static func copyText(_ it: AuditItem) -> String {
        var meta = [it.status]
        if let pr = it.pr { meta.append("PR \(pr)") }
        return "#\(it.id) \(it.task) (\(meta.joined(separator: ", ")))"
    }

    func copy(_ it: AuditItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Self.copyText(it), forType: .string)
    }

    /// Pilih tugas di widget Prompt Audit, isi "Status?" kalau kotak masih kosong, lalu fokuskan editor.
    /// Tidak pernah mengirim apa pun ke PM.
    /// Teks isian tombol aksi di popup detail (dikirim ke PM hanya kalau pengguna menekan Kirim).
    static let resumeText = "Lanjutkan tugas ini (resume dari hold)."
    static let waitPRText = "Kode sudah selesai, tandai menunggu PR (PR belum dibuka)."
    private static let presets = ["Status?", resumeText, waitPRText]

    /// `text`: isian untuk kotak Prompt; menimpa hanya kotak kosong atau isian bawaan sebelumnya (draf pengguna aman).
    func askPM(_ it: AuditItem, text: String = "Status?") {
        guard let pr = prompt else { return }
        if !pr.sending {
            pr.selectedItem = it.id
            let cur = pr.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if cur.isEmpty || Self.presets.contains(cur) { pr.text = text }
        }
        close()
        guard let w = pr.window, w.isVisible else { return }
        NSApp.activate()
        w.makeKey()
        DispatchQueue.main.async {
            guard let tv = pr.textView else { return }
            w.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        }
        DebugLog.write("audit detail askPM #\(it.id) text=\(pr.text.debugDescription)")
    }
}

// MARK: - Isi popup

/// Satu titik di linimasa tugas.
struct AuditTimelineEntry: Identifiable {
    let id: Int
    let at: Date
    let kind: String
    let note: String?
    /// Lama sejak titik sebelumnya (menit).
    let sincePrev: Int?

    var label: String {
        switch kind {
        case "mulai": return "Mulai"
        case "menunggu-pr": return "Menunggu PR"
        case "review": return "Review"
        case "revisi": return "Revisi"
        case "hold": return "Hold"
        case "lanjut": return "Lanjut"
        case "selesai": return "Selesai"
        case "batal": return "Batal"
        case "belum": return "Dibuka lagi"
        default: return kind.capitalized
        }
    }
    var icon: String {
        switch kind {
        case "mulai": return "play.fill"
        case "menunggu-pr": return "arrow.up.doc.fill"
        case "hold": return "pause.fill"
        case "lanjut": return "playpause.fill"
        case "review": return "eye.fill"
        case "revisi": return "arrow.triangle.2.circlepath"
        case "selesai": return "checkmark"
        case "batal": return "xmark"
        case "belum": return "arrow.uturn.backward"
        default: return "circle.fill"
        }
    }
}

extension AuditItem {
    /// History + startedAt/finishedAt digabung dan diurutkan (startedAt/finishedAt ditambahkan kalau belum tercatat).
    var timeline: [AuditTimelineEntry] {
        var raw = history.map { ($0.at, $0.kind, $0.note) }
        if let s = startedAt, !history.contains(where: { $0.kind == "mulai" }) { raw.append((s, "mulai", nil)) }
        if let f = finishedAt, !history.contains(where: { $0.kind == "selesai" }) { raw.append((f, "selesai", nil)) }
        raw.sort { $0.0 < $1.0 }
        var out: [AuditTimelineEntry] = []
        for (i, r) in raw.enumerated() {
            let prev = i > 0 ? raw[i - 1].0 : nil
            out.append(AuditTimelineEntry(id: i, at: r.0, kind: r.1, note: r.2,
                                          sincePrev: prev.map { max(0, Int(r.0.timeIntervalSince($0) / 60)) }))
        }
        return out
    }

    var prioRank: Int {
        switch priority.lowercased() { case "tinggi": return 0; case "sedang": return 1; case "rendah": return 2; default: return 3 }
    }
}

struct AuditDetailCard: View {
    @Environment(\.palette) var p
    @ObservedObject var audit: AuditStore
    let id: String
    let promptAvailable: Bool
    @State private var copied = false
    /// Mode manual (profil non-developer): tanpa bagian PR dan tombol PM; status diubah langsung di sini.
    @Environment(\.profile) private var profile
    @State private var confirmDelete = false

    var manual: Bool { !profile.isDeveloper }

    func setStatus(_ s: String) { audit.manualSetStatus(id, s) }

    func deleteTask() {
        if confirmDelete {
            AuditDetail.shared.close()
            audit.manualRemove(id)
        } else {
            confirmDelete = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { confirmDelete = false }
        }
    }

    static let width: CGFloat = 380
    static let dayTimeFmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Theme.idLocale; f.dateFormat = "d MMM HH.mm"; return f
    }()

    var item: AuditItem? { audit.items.first { $0.id == id } }

    var body: some View {
        Group {
            if let it = item {
                if p.isComic { comicCard(it) } else { classicCard(it) }
            } else {
                Text("Tugas #\(id) sudah tidak ada").padding(20)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.shadowPad)
    }

    // MARK: Data bersama

    func timeStr(_ d: Date) -> String {
        Calendar.current.isDate(d, inSameDayAs: audit.now) ? AuditStore.timeFmt.string(from: d) : Self.dayTimeFmt.string(from: d)
    }

    /// Menit nyata dari mulai sampai selesai (atau sampai sekarang kalau masih jalan).
    func actualMin(_ it: AuditItem) -> Int? {
        guard let s = it.startedAt ?? it.timeline.first?.at else { return nil }
        let end = it.isCancelled ? it.cancelledAt : (it.finishedAt ?? (it.isDone ? nil : audit.now))
        return end.map { max(0, Int($0.timeIntervalSince(s) / 60)) }
    }

    func durationLine(_ it: AuditItem) -> (text: String, over: Bool)? {
        let act = actualMin(it)
        guard act != nil || it.estimateMin != nil else { return nil }
        var parts: [String] = []
        if let a = act { parts.append((it.isClosed ? "aktual " : "berjalan ") + (a == 0 ? "<1m" : AuditStore.duration(a))) }
        if let e = it.estimateMin { parts.append("estimasi \(AuditStore.duration(e))") }
        if let a = act, let e = it.estimateMin, e > 0 {
            let pct = Int((Double(a) / Double(e) * 100).rounded())
            parts.append("\(pct)%")
            return (parts.joined(separator: " · "), a > e)
        }
        return (parts.joined(separator: " · "), false)
    }

    func doCopy(_ it: AuditItem) {
        AuditDetail.shared.copy(it)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
    }

    var prs: [String] { AuditDetail.prNumbers(item?.pr) }

    /// Aksi status di popup: Lanjutkan (hold), Tandai menunggu PR (sedang digarap), Buka PR (kalau ada PR).
    enum StatusAction: Hashable {
        case resume, waitPR, openPR
        var title: String {
            switch self { case .resume: return "Lanjutkan"; case .waitPR: return "Tandai menunggu PR"; case .openPR: return "Buka PR" }
        }
        var icon: String {
            switch self { case .resume: return "play.fill"; case .waitPR: return "arrow.up.doc.fill"; case .openPR: return "arrow.up.right.square" }
        }
        var needsPrompt: Bool { self != .openPR }
        func tint(_ p: Palette) -> Color {
            switch self {
            case .resume: return p.isComic ? Comic.yellow : StatusColor.hold
            case .waitPR: return p.isComic ? StatusColor.waitPRComic : StatusColor.waitPR
            case .openPR: return p.isComic ? Comic.blue : Color(hex: 0x8AB4FF)
            }
        }
        func help(_ it: AuditItem, _ promptAvailable: Bool) -> String {
            if needsPrompt && !promptAvailable { return "Widget Prompt Audit sedang disembunyikan" }
            switch self {
            case .resume: return "Isi Prompt Audit untuk PM: lanjutkan #\(it.id) (deskctl audit resume), tidak mengirim"
            case .waitPR: return "Isi Prompt Audit untuk PM: tandai #\(it.id) menunggu PR (deskctl audit waitpr), tidak mengirim"
            case .openPR: return "Buka PR di browser"
            }
        }
    }

    func statusActions(_ it: AuditItem) -> [StatusAction] {
        if manual { return [] }
        var out: [StatusAction] = []
        if it.isHold { out.append(.resume) }
        if it.isRunning || (it.isHold && ["berjalan", "revisi"].contains(it.holdFrom ?? "berjalan")) { out.append(.waitPR) }
        if !prs.isEmpty { out.append(.openPR) }
        return out
    }

    func run(_ a: StatusAction, _ it: AuditItem) {
        switch a {
        case .resume: AuditDetail.shared.askPM(it, text: AuditDetail.resumeText)
        case .waitPR: AuditDetail.shared.askPM(it, text: AuditDetail.waitPRText)
        case .openPR: if let n = prs.first { AuditDetail.shared.openPR(n) }
        }
    }

    // MARK: Klasik (Pastel / Anime)

    func classicCard(_ it: AuditItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Text("#\(it.id)").font(Theme.font(15, .heavy)).foregroundStyle(p.accent)
                if !it.area.isEmpty {
                    Text(it.area).font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(p.soft))
                }
                Spacer(minLength: 4)
                ConflictChip(item: it)
                AuditStatusChip(item: it)
                Button(action: { AuditDetail.shared.close() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(p.soft))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Tutup (Esc)")
            }
            Text(it.task).font(Theme.font(14, .bold)).foregroundStyle(p.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                metaChip(dot: AuditPrio.color(it.priority, comic: false), "Prioritas \(it.priority.isEmpty ? "–" : it.priority)")
                if !it.scale.isEmpty { metaChip(nil, "Skala \(it.scale)") }
                if it.revisions > 0 {
                    metaChip(dot: RevisiColor.classic, "↻ \(it.revisions)× revisi")
                }
            }
            if let d = durationLine(it) {
                HStack(spacing: 5) {
                    Image(systemName: "timer").font(.system(size: 10, weight: .bold))
                    Text(d.text).font(Theme.font(11, .semibold)).monospacedDigit()
                }
                .foregroundStyle(d.over ? RevisiColor.classic : p.inkSoft)
            }
            classicTimeline(it)
            if it.isCancelled {
                classicSection("Dibatalkan" + (it.cancelledAt.map { " · " + timeStr($0) } ?? "")) {
                    Text(it.cancelReason ?? "Tanpa alasan").font(Theme.font(12)).foregroundStyle(p.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if it.isHold {
                classicSection("Hold" + (it.holdSince.map { " · sejak " + timeStr($0) } ?? "")
                               + (it.holdFrom.map { " · dari " + StatusColor.label($0).lowercased() } ?? "")) {
                    Text(it.holdNote ?? "Tanpa alasan").font(Theme.font(12)).foregroundStyle(p.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let n = it.note { classicSection("Catatan") { Text(n).font(Theme.font(12)).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true) } }
            if it.isRevision, let n = it.revisionNote {
                classicSection("Revisi terakhir") { Text(n).font(Theme.font(12)).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true) }
            }
            if let pr = it.pr, !manual {
                classicSection("Pull request") {
                    if prs.isEmpty {
                        Text(pr).font(Theme.font(12)).foregroundStyle(p.ink)
                    } else {
                        FlowRow(spacing: 5) {
                            ForEach(prs, id: \.self) { n in
                                Button(action: { AuditDetail.shared.openPR(n) }) {
                                    Label(AuditDetail.prLabel(n), systemImage: "arrow.up.right.square")
                                }
                                .buttonStyle(PillButtonStyle(fill: p.soft))
                                .help(AuditDetail.prURL(n)?.absoluteString ?? "")
                                .pointingHand()
                            }
                        }
                        ConflictNote(item: it)
                    }
                }
            }
            if !statusActions(it).isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(statusActions(it), id: \.self) { a in
                        Button(action: { run(a, it) }) { Label(a.title, systemImage: a.icon) }
                            .buttonStyle(PillButtonStyle(fill: a.tint(p).opacity(p.isAnime ? 0.45 : 0.32)))
                            .disabled(a.needsPrompt && !promptAvailable)
                            .opacity(a.needsPrompt && !promptAvailable ? 0.5 : 1)
                            .help(a.help(it, promptAvailable))
                            .pointingHand()
                    }
                }
            }
            if manual {
                FlowRow(spacing: 6) {
                    ForEach(ManualTasks.statuses, id: \.self) { s in
                        Button(action: { setStatus(s) }) { Text(StatusColor.label(s)) }
                            .buttonStyle(PillButtonStyle(fill: p.soft, selected: it.status == s))
                            .help("Ubah status ke \(StatusColor.label(s).lowercased())")
                            .pointingHand()
                    }
                    Button(action: deleteTask) { Label(confirmDelete ? "Yakin hapus?" : "Hapus", systemImage: "trash") }
                        .buttonStyle(PillButtonStyle(fill: Color(hex: 0xE5484D).opacity(confirmDelete ? 0.55 : 0.2)))
                        .help(confirmDelete ? "Klik sekali lagi untuk menghapus" : "Hapus tugas ini")
                        .pointingHand()
                }
            }
            HStack(spacing: 8) {
                if !manual {
                Button(action: { AuditDetail.shared.askPM(it) }) { Label("Tanya PM", systemImage: "bubble.left.fill") }
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: promptAvailable))
                    .disabled(!promptAvailable)
                    .help(promptAvailable ? "Pilih #\(it.id) di Prompt Audit dan fokuskan kotak teks (tidak mengirim)"
                                          : "Widget Prompt Audit sedang disembunyikan")
                    .pointingHand()
                if promptAvailable {
                    Text(PMSessionStore.shared.preview(item: it.id).shortLabel).font(Theme.font(10, .semibold))
                        .foregroundStyle(p.inkSoft).lineLimit(1).help("Tab tujuan pertanyaan tentang #\(it.id)")
                }
                }
                Button(action: { doCopy(it) }) { Label(copied ? "Tersalin" : "Salin", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(PillButtonStyle(fill: p.soft))
                    .help(AuditDetail.copyText(it))
                    .pointingHand()
                Spacer(minLength: 0)
                Text("Esc untuk tutup").font(Theme.font(9.5)).foregroundStyle(p.inkSoft)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(p.isAnime ? Color(hex: 0x241B45, alpha: 0.92) : Color.white.opacity(0.97))
        })
        .overlay(shape.strokeBorder(p.isAnime ? p.cardStroke : p.accent.opacity(0.45), lineWidth: 1.5))
        .shadow(color: p.shadow.opacity(1.6), radius: 12, x: 0, y: 5)
    }

    private func metaChip(dot: Color? = nil, _ s: String) -> some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(s).font(Theme.font(10.5, .semibold)).foregroundStyle(p.ink).lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(Capsule().fill(p.rowFill))
    }
    private func metaChip(_ dot: Color?, _ s: String) -> some View { metaChip(dot: dot, s) }

    private func classicSection<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(Theme.font(9.5, .bold)).foregroundStyle(p.inkSoft).tracking(0.5)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func classicTimeline(_ it: AuditItem) -> some View {
        let tl = it.timeline
        classicSection("Linimasa") {
            if tl.isEmpty {
                Text("Belum dimulai").font(Theme.font(12)).foregroundStyle(p.inkSoft)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(tl) { e in
                        HStack(alignment: .top, spacing: 8) {
                            Text(timeStr(e.at)).font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft)
                                .monospacedDigit().frame(width: 62, alignment: .trailing)
                            ZStack(alignment: .top) {
                                if e.id < tl.count - 1 { Rectangle().fill(p.line).frame(width: 2).padding(.top, 8) }
                                Image(systemName: e.icon).font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                                    .frame(width: 18, height: 18).background(Circle().fill(kindColor(e.kind)))
                            }
                            .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(e.label).font(Theme.font(12, .bold)).foregroundStyle(p.ink)
                                    if let m = e.sincePrev {
                                        Text("+\(m == 0 ? "<1m" : AuditStore.duration(m))").font(Theme.font(10, .semibold))
                                            .foregroundStyle(p.inkSoft).monospacedDigit()
                                    }
                                }
                                if let n = e.note, !n.isEmpty {
                                    Text(n).font(Theme.font(10.5)).foregroundStyle(p.inkSoft).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.bottom, 7)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    func kindColor(_ k: String) -> Color {
        switch k {
        case "mulai": return p.isComic ? Comic.red : p.accent
        case "review": return p.isComic ? Comic.blue : Color(hex: 0x6F9BFF)
        case "revisi": return p.isComic ? RevisiColor.comic : RevisiColor.classic
        case "menunggu-pr": return p.isComic ? StatusColor.waitPRComic : StatusColor.waitPR
        case "hold": return Color(hex: 0xB8895A)
        case "lanjut": return p.isComic ? Comic.red : p.accent
        case "selesai": return TimelineWidget.doneGreen
        case "batal": return TimelineWidget.cancelGrey
        default: return p.line
        }
    }

    // MARK: Komik

    func comicCard(_ it: AuditItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("#\(it.id)").font(Comic.title(24)).foregroundStyle(Comic.red)
                if !it.area.isEmpty {
                    Text(it.area.uppercased()).font(Comic.title(12)).foregroundStyle(Comic.ink)
                        .padding(.horizontal, 5).background(Comic.yellow)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                        .rotationEffect(.degrees(-2))
                }
                Spacer(minLength: 4)
                ConflictChip(item: it)
                AuditStatusChip(item: it)
                Button(action: { AuditDetail.shared.close() }) { Text("✕") }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 13, tilt: 0))
                    .keyboardShortcut(.cancelAction)
                    .help("Tutup (Esc)")
            }
            Text(it.task).font(Comic.handBold(14)).foregroundStyle(Comic.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                comicTag("PRIO \(it.priority.isEmpty ? "–" : it.priority.uppercased())", AuditPrio.color(it.priority, comic: true))
                if !it.scale.isEmpty { comicTag("SKALA \(it.scale.uppercased())", .white) }
                if it.revisions > 0 { comicTag("↻ \(it.revisions)× REVISI", RevisiColor.comic) }
            }
            if let d = durationLine(it) {
                Text(d.text.uppercased()).font(Comic.bold(12)).foregroundStyle(d.over ? Comic.red : Comic.ink.opacity(0.8))
            }
            comicSection("LINIMASA") {
                let tl = it.timeline
                if tl.isEmpty {
                    Text("Belum dimulai").font(Comic.hand(12)).foregroundStyle(Comic.ink.opacity(0.7))
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(tl) { e in
                            HStack(alignment: .top, spacing: 6) {
                                Text(timeStr(e.at)).font(Comic.title(13)).foregroundStyle(Comic.ink)
                                    .frame(width: 70, alignment: .trailing)
                                Text(e.label.uppercased()).font(Comic.title(11)).foregroundStyle(.white)
                                    .padding(.horizontal, 4).background(kindColor(e.kind))
                                    .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                                VStack(alignment: .leading, spacing: 0) {
                                    if let m = e.sincePrev {
                                        Text("+\(m == 0 ? "<1m" : AuditStore.duration(m))").font(Comic.bold(11)).foregroundStyle(Comic.ink.opacity(0.7))
                                    }
                                    if let n = e.note, !n.isEmpty {
                                        Text(n).font(Comic.hand(11)).foregroundStyle(Comic.ink).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            if it.isCancelled {
                comicSection("DIBATALKAN" + (it.cancelledAt.map { " · " + timeStr($0) } ?? "")) {
                    Text(it.cancelReason ?? "Tanpa alasan").font(Comic.hand(12)).foregroundStyle(Comic.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if it.isHold {
                comicSection("HOLD" + (it.holdSince.map { " · SEJAK " + timeStr($0) } ?? "")
                             + (it.holdFrom.map { " · DARI " + StatusColor.label($0).uppercased() } ?? "")) {
                    Text(it.holdNote ?? "Tanpa alasan").font(Comic.hand(12)).foregroundStyle(Comic.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let n = it.note { comicSection("CATATAN") { Text(n).font(Comic.hand(12)).foregroundStyle(Comic.ink).fixedSize(horizontal: false, vertical: true) } }
            if it.isRevision, let n = it.revisionNote {
                comicSection("REVISI TERAKHIR") { Text(n).font(Comic.hand(12)).foregroundStyle(Comic.ink).fixedSize(horizontal: false, vertical: true) }
            }
            if let pr = it.pr, !manual {
                comicSection("PULL REQUEST") {
                    if prs.isEmpty {
                        Text(pr).font(Comic.hand(12)).foregroundStyle(Comic.ink)
                    } else {
                        FlowRow(spacing: 8) {
                            ForEach(prs, id: \.self) { n in
                                Button(action: { AuditDetail.shared.openPR(n) }) { Text("PR \(AuditDetail.prLabel(n).uppercased()) ↗") }
                                    .buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 13, tilt: -1))
                                    .help(AuditDetail.prURL(n)?.absoluteString ?? "")
                                    .pointingHand()
                            }
                        }
                        .padding(.bottom, 3)
                        ConflictNote(item: it)
                    }
                }
            }
            if !statusActions(it).isEmpty {
                FlowRow(spacing: 8) {
                    ForEach(statusActions(it), id: \.self) { a in
                        let on = !a.needsPrompt || promptAvailable
                        Button(action: { run(a, it) }) { Text(a.title.uppercased() + (a == .openPR ? " ↗" : "!")) }
                            .buttonStyle(StickerButtonStyle(fill: on ? a.tint(p) : .white,
                                                            text: on ? (a == .resume ? Comic.ink : .white) : Comic.ink.opacity(0.4),
                                                            size: 13, tilt: a == .resume ? -1.5 : 1.5))
                            .disabled(!on)
                            .help(a.help(it, promptAvailable))
                            .pointingHand()
                    }
                }
                .padding(.bottom, 3)
            }
            if manual {
                FlowRow(spacing: 8) {
                    ForEach(ManualTasks.statuses, id: \.self) { s in
                        Button(action: { setStatus(s) }) { Text(StatusColor.label(s).uppercased()) }
                            .buttonStyle(StickerButtonStyle(fill: it.status == s ? Comic.cyan : .white, size: 13, tilt: 0))
                            .help("Ubah status ke \(StatusColor.label(s).lowercased())")
                            .pointingHand()
                    }
                    Button(action: deleteTask) { Text(confirmDelete ? "YAKIN HAPUS?" : "HAPUS") }
                        .buttonStyle(StickerButtonStyle(fill: confirmDelete ? Comic.red : .white,
                                                        text: confirmDelete ? .white : Comic.ink, size: 13, tilt: 1))
                        .help(confirmDelete ? "Klik sekali lagi untuk menghapus" : "Hapus tugas ini")
                        .pointingHand()
                }
                .padding(.bottom, 3)
            }
            HStack(spacing: 10) {
                if !manual {
                Button(action: { AuditDetail.shared.askPM(it) }) { Text("TANYA PM!") }
                    .buttonStyle(StickerButtonStyle(fill: promptAvailable ? Comic.red : .white,
                                                    text: promptAvailable ? .white : Comic.ink.opacity(0.4), size: 14, tilt: -2))
                    .disabled(!promptAvailable)
                    .help(promptAvailable ? "Pilih #\(it.id) di Prompt Audit dan fokuskan kotak teks (tidak mengirim)"
                                          : "Widget Prompt Audit sedang disembunyikan")
                    .pointingHand()
                if promptAvailable {
                    Text(PMSessionStore.shared.preview(item: it.id).shortLabel).font(Comic.bold(11))
                        .foregroundStyle(Comic.ink).lineLimit(1).help("Tab tujuan pertanyaan tentang #\(it.id)")
                }
                }
                Button(action: { doCopy(it) }) { Text(copied ? "TERSALIN ✓" : "SALIN") }
                    .buttonStyle(StickerButtonStyle(fill: Comic.yellow, size: 14, tilt: 1))
                    .help(AuditDetail.copyText(it))
                    .pointingHand()
                Spacer(minLength: 0)
                Text("ESC = TUTUP").font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.6))
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(ZStack { Comic.paper; Halftone() })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: 6, y: 6))
    }

    private func comicTag(_ s: String, _ fill: Color) -> some View {
        Text(s).font(Comic.title(11)).foregroundStyle(Comic.ink).lineLimit(1)
            .padding(.horizontal, 5).background(fill)
            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
    }

    private func comicSection<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Comic.title(12)).foregroundStyle(.white).padding(.horizontal, 5).background(Comic.ink)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Baris yang membungkus ke bawah kalau tidak muat (untuk tombol PR).
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, w: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); w = max(w, x - spacing)
        }
        return CGSize(width: w, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}

// MARK: - Link PR di tabel

/// Chip "#806" yang langsung membuka PR di browser (tidak membuka popup detail); hover = garis bawah + kursor tangan.
struct PRLink: View {
    @Environment(\.palette) private var p
    let number: String
    @State private var hover = false

    var body: some View {
        Button(action: { NSWorkspace.shared.open(AuditDetail.prURL(number) ?? URL(fileURLWithPath: "/")) }) {
            Text(AuditDetail.prLabel(number))
                .font(p.isComic ? Comic.title(10.5) : Theme.font(9.5, .bold))
                .underline(hover)
                .foregroundStyle(p.isComic ? Comic.ink : (p.isAnime ? Color(hex: 0x9CC4FF) : Color(hex: 0x3D6FD6)))
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.75)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background {
                    if p.isComic { Rectangle().fill(Comic.cyan.opacity(hover ? 0.8 : 0.45)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2)) }
                    else { Capsule().fill(Color(hex: 0x8AB4FF, alpha: hover ? 0.4 : 0.22)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HoverTracker { hover = $0 })
        .help(AuditDetail.prURL(number)?.absoluteString ?? "")
    }
}

/// Kolom PR di tabel: chip pertama + "+N" (sisanya di popup detail).
struct PRChips: View {
    @Environment(\.palette) private var p
    let pr: String?
    var inline = false

    var body: some View {
        let ns = AuditDetail.prNumbers(pr)
        if inline {
            HStack(spacing: 3) { ForEach(ns.prefix(3), id: \.self) { PRLink(number: $0) } }
        } else if let first = ns.first {
            VStack(alignment: .leading, spacing: 1) {
                PRLink(number: first)
                if ns.count > 1 {
                    Text("+\(ns.count - 1)").font(p.isComic ? Comic.bold(10) : Theme.font(9, .bold))
                        .foregroundStyle(p.isComic ? Comic.ink.opacity(0.7) : p.inkSoft)
                        .help("PR lain: " + ns.dropFirst().map { "#\($0)" }.joined(separator: " ") + " (klik baris untuk detail)")
                }
            }
        }
    }
}

// MARK: - Hover & kursor

/// Lapisan pelacak hover (tanpa menangkap klik/scroll): aktif juga saat app tidak aktif,
/// dan mengganti kursor menjadi tangan.
struct HoverTracker: NSViewRepresentable {
    var onHover: (Bool) -> Void

    final class V: NSView {
        var onHover: (Bool) -> Void = { _ in }
        private var inside = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) {
            guard !inside else { return }
            inside = true; onHover(true); NSCursor.pointingHand.push()
        }
        override func mouseExited(with event: NSEvent) { leave() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { leave() }
        }
        private func leave() {
            guard inside else { return }
            inside = false; onHover(false); NSCursor.pop()
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onHover = onHover; return v }
    func updateNSView(_ v: V, context: Context) { v.onHover = onHover }
}

extension View {
    /// Kursor tangan saat hover (tanpa mengubah tampilan).
    func pointingHand() -> some View { background(HoverTracker { _ in }) }
}

// MARK: - Uji otomatis (hanya dengan --debug)

/// Membaca AppPaths.support/audit-test.txt (satu perintah per baris):
/// `open <id>` (popup di tengah widget Audit), `close`, `frames` (log frame jendela, koordinat layar kiri-atas),
/// `filter semua|aktif|belum|selesai`, `snapshot <tema> <id> <path.png>` (render offscreen widget + popup
/// tanpa mengganti tema aktif), `askpm <id>` (hanya memilih + fokus Prompt Audit, tidak mengirim), `copy <id>`.
@MainActor
enum AuditDebug {
    static let url = AppPaths.support.appendingPathComponent("audit-test.txt")
    private static var timer: Timer?
    private static var keep: [NSWindow] = []

    static func start() {
        guard DebugLog.enabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { poll() }
        }
    }

    private static func window(_ id: String) -> NSWindow? {
        NSApp.windows.first { ($0 as? WidgetWindow)?.widgetID == id }
    }

    /// NSRect (kiri-bawah) → "x,y,w,h" kiri-atas untuk `screencapture -R`.
    private static func cg(_ r: NSRect) -> String {
        let top = NSScreen.screens.first?.frame.maxY ?? r.maxY
        return "\(Int(r.minX)),\(Int(top - r.maxY)),\(Int(r.width)),\(Int(r.height))"
    }

    private static func poll() {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: url)
        let d = AuditDetail.shared
        for line in text.split(separator: "\n") {
            let a = line.split(separator: " ").map(String.init)
            guard let cmd = a.first else { continue }
            DebugLog.write("audit test: \(line)")
            switch cmd {
            case "open" where a.count > 1:
                var anchor: NSPoint?
                if let w = window(a.count > 2 ? a[2] : "audit") { anchor = NSPoint(x: w.frame.midX - 120, y: w.frame.maxY - 150) }
                d.open(a[1], anchor: anchor)
            case "close": d.close()
            case "frames":
                let aw = window("audit").map { cg($0.frame) } ?? "-"
                let tw = window("timeline").map { cg($0.frame) } ?? "-"
                let pw = d.panelFrame.map(cg) ?? "-"
                DebugLog.write("audit frames audit=\(aw) timeline=\(tw) panel=\(pw)")
            case "filter" where a.count > 1: UserDefaults.standard.set(a[1], forKey: "audit.filter")
            case "askpm" where a.count > 1:
                if let it = d.audit?.items.first(where: { $0.id == a[1] }) { d.askPM(it) }
            case "copy" where a.count > 1:
                if let it = d.audit?.items.first(where: { $0.id == a[1] }) {
                    d.copy(it); DebugLog.write("audit copy: \(AuditDetail.copyText(it))")
                }
            case "day" where a.count > 1:      // day <yyyy-MM-dd|today>
                if a[1] == "today" { DaySelection.shared.goToday() }
                else if let d = DaySelection.isoDay.date(from: a[1]) { DaySelection.shared.select(d) }
            case "snapday" where a.count > 4:  // snapday <tema> <yyyy-MM-dd> <audit.json uji> <out.png>
                if let k = ThemeKind(rawValue: a[1]), let d = DaySelection.isoDay.date(from: a[2]) {
                    snapDay(k, day: d, file: URL(fileURLWithPath: a[3]), out: URL(fileURLWithPath: a[4...].joined(separator: " ")))
                }
            case "snapcal" where a.count > 2:  // snapcal <tema> <out.png> — Kalender dengan titik aktivitas
                if let k = ThemeKind(rawValue: a[1]), let audit = d.audit {
                    let spec = Layouts.spec("calendar", k)
                    render(CalendarWidget(audit: audit), k, NSSize(width: spec.cardSize.width + Theme.shadowPad * 2,
                                                                  height: spec.cardSize.height + Theme.shadowPad * 2),
                           URL(fileURLWithPath: a[2...].joined(separator: " ")))
                }
            case "snapnotes" where a.count > 3:  // snapnotes <tema> <yyyy-MM-dd> <out.png> — Catatan tanggal itu
                if let k = ThemeKind(rawValue: a[1]), let day = DaySelection.isoDay.date(from: a[2]) {
                    let sel = DaySelection(fixed: day)
                    let store = NotesStore(selection: sel)
                    keepStores += [sel, store]
                    let spec = Layouts.spec("notes", k)
                    render(NotesWidget(store: store, sel: sel), k, NSSize(width: spec.cardSize.width + Theme.shadowPad * 2,
                                                                       height: spec.cardSize.height + Theme.shadowPad * 2),
                           URL(fileURLWithPath: a[3...].joined(separator: " ")))
                }
            // Dialog PM (uji): pmfake <file|off>, pmtarget <pane|off>, pmdry on|off, pmpoll,
            // pmclick <n>, pmother <teks>, pmesc, pmsnap <tema> <out.png>, pmframe
            case "pmfake" where a.count > 1: PMDialogWatcher.shared.fakeScreenPath = a[1] == "off" ? nil : a[1...].joined(separator: " ")
            case "pmtarget" where a.count > 1: PMDialogWatcher.shared.targetOverride = a[1] == "off" ? nil : a[1]
            case "pmdry" where a.count > 1: PMDialogWatcher.shared.dryRunSend = a[1] == "on"
            case "pmpoll": PMDialogWatcher.shared.poll()
            case "pmclick" where a.count > 1:
                if let n = Int(a[1]), let o = PMDialogWatcher.shared.dialog?.options.first(where: { $0.number == n }) {
                    PMDialogWatcher.shared.choose(o)
                }
            case "pmother" where a.count > 1: PMDialogWatcher.shared.answerOther(a[1...].joined(separator: " "))
            case "pmesc": PMDialogWatcher.shared.cancel()
            case "pmframe": DebugLog.write("pm dialog frame=\(PMDialogWatcher.shared.panelFrame.map(cg) ?? "-") state=\(PMDialogWatcher.shared.sendState)")
            case "pmsnap" where a.count > 2:
                if let k = ThemeKind(rawValue: a[1]) {
                    let card = PMDialogCard()
                    let size = NSHostingView(rootView: card.environment(\.palette, k.palette)).fittingSize
                    render(card, k, NSSize(width: size.width + 40, height: size.height + 40), URL(fileURLWithPath: a[2...].joined(separator: " ")))
                }
            case "runcollapse" where a.count > 1:   // runcollapse on|off — lipat bagian "Sedang digarap"
                UserDefaults.standard.set(a[1] == "on", forKey: "audit.runningCollapsed")
            case "snapshot" where a.count > 3:
                if let k = ThemeKind(rawValue: a[1]) { snapshot(k, id: a[2], out: URL(fileURLWithPath: a[3...].joined(separator: " "))) }
            default: break
            }
        }
    }

    private static func snapshot(_ k: ThemeKind, id: String, out: URL) {
        guard let audit = d_audit else { return }
        let spec = Layouts.spec("audit", k)
        let wsize = NSSize(width: spec.cardSize.width + Theme.shadowPad * 2, height: spec.cardSize.height + Theme.shadowPad * 2)
        let size = NSSize(width: wsize.width + AuditDetailCard.width + Theme.shadowPad * 2, height: wsize.height + 160)
        let bg = k.wallpaper.flatMap { NSImage(contentsOf: $0) }
        let prev = audit.selectedId
        audit.selectedId = id
        let view = HStack(alignment: .top, spacing: 0) {
            AuditWidget(store: audit).frame(width: wsize.width, height: wsize.height)
            AuditDetailCard(audit: audit, id: id, promptAvailable: true).padding(.top, 40)
        }
        .environment(\.palette, k.palette)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background {
            if let bg {
                Image(nsImage: bg).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height).clipped()
            }
        }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: k == .anime ? .darkAqua : .aqua)
        w.contentView = host
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
            }
            audit.selectedId = prev
            DebugLog.write("audit snapshot \(k.rawValue) #\(id) -> \(out.path)")
            keep.removeAll { $0 === w }
        }
    }

    private static var d_audit: AuditStore? { AuditDetail.shared.audit }
    private static var keepStores: [AnyObject] = []

    /// Widget Audit untuk tanggal tetap dari file audit.json uji (tanpa mengubah tanggal/tema aktif).
    private static func snapDay(_ k: ThemeKind, day: Date, file: URL, out: URL) {
        let store = AuditStore(fileURL: file)
        let sel = DaySelection(fixed: day)
        keepStores += [store, sel]
        let spec = Layouts.spec("audit", k)
        render(AuditWidget(store: store, day: sel), k,
               NSSize(width: spec.cardSize.width + Theme.shadowPad * 2, height: spec.cardSize.height + Theme.shadowPad * 2), out)
    }

    static func render<V: View>(_ v: V, _ k: ThemeKind, _ size: NSSize, _ out: URL) {
        let bg = k.wallpaper.flatMap { NSImage(contentsOf: $0) }
        let view = v.environment(\.palette, k.palette)
            .frame(width: size.width, height: size.height)
            .background {
                if let bg {
                    Image(nsImage: bg).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height).clipped()
                }
            }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: k == .anime ? .darkAqua : .aqua)
        w.contentView = host
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
            }
            DebugLog.write("audit render \(k.rawValue) -> \(out.path)")
            keep.removeAll { $0 === w }
        }
    }
}
