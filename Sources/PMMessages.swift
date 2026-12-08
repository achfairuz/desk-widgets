import SwiftUI
import AppKit
import UserNotifications

// MARK: - Kabar dari PM (`deskctl notify`)
//
// PM menulis kabar ke AppPaths.support/pm-messages.json lewat `deskctl notify "<judul>" "<isi>" [--item id] [--url link]`
// (50 terakhir). App memeriksa tanggal ubah file tiap 1,5 dtk; pesan baru → gelembung "PM" di riwayat Prompt Audit
// (titik "baru" sampai dibuka) + notifikasi macOS "PM · <judul>" (Jangan Ganggu diatur macOS).

struct PMMessage: Identifiable, Equatable {
    let id: String
    let at: Date
    let title: String
    let body: String
    let item: String?
    let url: URL?
    /// nil = kabar biasa (`deskctl notify`); "reply" = balasan prompt (`deskctl reply`).
    var kind: String? = nil
    /// Pane sesi PM yang mengirim (env HERDR_PANE_ID / TMUX_PANE saat deskctl dijalankan); balasan dikirim ke sana.
    var origin: PaneOrigin? = nil
}

@MainActor
final class PMMessageStore: ObservableObject {
    static let shared = PMMessageStore()
    static let fileURL = AppPaths.support.appendingPathComponent("pm-messages.json")

    @Published private(set) var messages: [PMMessage] = []      // terbaru dulu
    @Published private(set) var seen: Set<String>
    private var known: Set<String> = []
    private var lastMod: Date?
    private var timer: Timer?
    private var started = false

    private init() {
        seen = Set(UserDefaults.standard.stringArray(forKey: "pmmsg.seen") ?? [])
    }

    func start() {
        guard !started else { return }
        started = true
        reload(notify: false)                       // pesan lama saat app dibuka: tanpa notifikasi
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload(notify: true) }
        }
    }

    /// Berhenti memantau pm-messages.json (profil tanpa PM); start() berikutnya tidak memberi notifikasi pesan lama.
    func stop() {
        guard started else { return }
        started = false
        timer?.invalidate(); timer = nil
    }

    func isNew(_ m: PMMessage) -> Bool { !seen.contains(m.id) }
    var unreadCount: Int { messages.filter(isNew).count }

    func markSeen(_ id: String) {
        guard !seen.contains(id) else { return }
        seen.insert(id)
        let keep = Set(messages.map(\.id))
        UserDefaults.standard.set(Array(seen.intersection(keep.union([id]))), forKey: "pmmsg.seen")
    }

    func reload(notify: Bool) {
        let mod = (try? FileManager.default.attributesOfItem(atPath: Self.fileURL.path))?[.modificationDate] as? Date
        guard mod != lastMod else { return }
        lastMod = mod
        guard let data = try? Data(contentsOf: Self.fileURL),
              let arr = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["messages"] as? [[String: Any]] else {
            if mod == nil { messages = [] }
            return
        }
        let list = arr.compactMap { d -> PMMessage? in
            guard let id = d["id"] as? String, let at = CalendarBridge.parseDate(d["at"]) else { return nil }
            let item = (d["item"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let url = (d["url"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            return PMMessage(id: id, at: at, title: d["title"] as? String ?? "", body: d["body"] as? String ?? "", item: item, url: url,
                             kind: (d["kind"] as? String).flatMap { $0.isEmpty ? nil : $0 }, origin: PaneOrigin(d))
        }.sorted { $0.at > $1.at }
        let fresh = list.filter { !known.contains($0.id) }
        known.formUnion(list.map(\.id))
        if list != messages { messages = list }
        DebugLog.write("pm messages reloaded n=\(list.count) baru=\(fresh.count)")
        guard notify else { return }
        for m in fresh.prefix(3) where isNew(m) { post(m) }
    }

    private func post(_ m: PMMessage) {
        // Balasan `deskctl reply` untuk prompt yang sedang ditunggu: notifikasi dikirim oleh PromptReplyWatcher.
        if m.kind == "reply", PromptReplyPopup.store?.replies.isWatching == true { return }
        let c = UNMutableNotificationContent()
        c.title = "PM · " + (m.title.isEmpty ? "Kabar baru" : m.title)
        if let item = m.item { c.subtitle = "#\(item)" }
        c.body = PMReplyParser.snippet(m.body.isEmpty ? m.title : m.body)
        c.userInfo = ["pmMessage": m.id]
        let req = UNNotificationRequest(identifier: "desk-widgets-pmmsg-\(m.id)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in DebugLog.write("pm message notification \(m.id) err=\(String(describing: err))") }
    }
}

// MARK: - Popup pesan PM (isi lengkap + balas)

@MainActor
enum PMMessagePopup {
    private static var panel: AuditDetailPanel?
    weak static var prompt: PromptStore?

    static func open(_ id: String, focusReply: Bool = false) {
        guard let prompt, PMMessageStore.shared.messages.contains(where: { $0.id == id }) else { return }
        close()
        PromptReplyPopup.close()
        AuditDetail.shared.close()
        PMMessageStore.shared.markSeen(id)
        let host = NSHostingView(rootView: ThemedRoot(content: PMMessageCard(prompt: prompt, id: id, focusOnAppear: focusReply)))
        let size = host.fittingSize
        let p = AuditDetailPanel(size: size)
        p.appearance = NSAppearance(named: ThemeManager.shared.kind == .anime ? .darkAqua : .aqua)
        p.contentView = host
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        var o = NSPoint(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2)
        if let w = prompt.window, w.isVisible { o = NSPoint(x: w.frame.midX - size.width / 2, y: w.frame.maxY - 40) }
        o.x = min(max(o.x, vf.minX), vf.maxX - size.width)
        o.y = min(max(o.y, vf.minY), vf.maxY - size.height)
        p.setFrameOrigin(o)
        p.onClose = { [weak p] in
            guard let p, panel === p else { return }
            close()
        }
        panel = p
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        DebugLog.write("pm message popup open \(id)")
    }

    static func close() {
        guard let p = panel else { return }
        panel = nil
        p.onClose = nil
        p.orderOut(nil)
    }

    /// Klik notifikasi: tampilkan widget Prompt Audit lalu buka pesan itu.
    static func showFromNotification(_ id: String) {
        prompt?.window?.orderFrontRegardless()
        open(id, focusReply: false)
    }
}

struct PMMessageCard: View {
    @Environment(\.palette) var p
    @ObservedObject var prompt: PromptStore
    @ObservedObject var msgs = PMMessageStore.shared
    @ObservedObject var pmSessions = PMSessionStore.shared
    let id: String
    var focusOnAppear = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    static let width: CGFloat = 460
    var m: PMMessage? { msgs.messages.first { $0.id == id } }

    /// Balasan masuk ke percakapan terakhir item yang sama (kalau ada), selain itu prompt baru untuk item itu.
    var thread: UUID? {
        guard let item = m?.item, let e = prompt.history.first(where: { $0.item == item }) else { return nil }
        return e.parent ?? e.id
    }

    func send(_ t: String) {
        guard let m, !prompt.sending else { return }
        // Kabar tentang tugas → pemilik tugas; selain itu kembali ke sesi PM yang mengirim kabar ini.
        prompt.sendReply(t, item: m.item, thread: thread, origin: m.origin)
        if t == draft { draft = "" }
    }

    var choices: [ReplyChoices.Choice] { m.map { ReplyChoices.parse($0.body) } ?? [] }

    var body: some View {
        Group {
            if let m {
                if p.isComic { comic(m) } else { classic(m) }
            } else {
                Text("Pesan sudah tidak ada").padding(20)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.shadowPad)
        .onAppear { if focusOnAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true } } }
    }

    var statusText: String? {
        if let pend = prompt.pending, !pend.fromEditor {
            switch pend.phase {
            case .checking: return "Memeriksa terminal PM…"
            case .waiting: return "Terminal PM sedang diketik — menunggu…"
            case .confirm(let w): return "Tidak bisa cek terminal PM (\(w)). Buka Prompt Audit untuk kirim tetap."
            }
        }
        if let f = prompt.feedback { return f.message }
        return nil
    }

    func meta(_ m: PMMessage) -> String {
        PromptStore.timeFmt.string(from: m.at) + (m.item.map { " · #\($0)" } ?? "") + (m.origin.map { " · ← \($0.label)" } ?? "")
    }

    func classic(_ m: PMMessage) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("PM").font(Theme.font(11, .heavy)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(p.accent))
                Text(meta(m)).font(Theme.font(11, .semibold)).foregroundStyle(p.inkSoft)
                Spacer(minLength: 4)
                Button(action: { PMMessagePopup.close() }) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.inkSoft)
                        .frame(width: 22, height: 22).background(Circle().fill(p.soft))
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Tutup (Esc)")
            }
            if !m.title.isEmpty { Text(m.title).font(Theme.font(15, .bold)).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true) }
            if !m.body.isEmpty {
                ScrollView(.vertical) {
                    Text(m.body).font(Theme.font(12.5)).foregroundStyle(p.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(260, PromptReplyCard.estimatedHeight(m.body, tabular: false) + 6))
            }
            if let u = m.url {
                Button(action: { NSWorkspace.shared.open(u) }) { Label("Buka link", systemImage: "arrow.up.right.square") }
                    .buttonStyle(PillButtonStyle(fill: p.soft)).pointingHand().help(u.absoluteString)
            }
            quick
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Balas PM…", text: $draft, axis: .vertical).lineLimit(1...4).focused($focused)
                    .textFieldStyle(.plain).font(Theme.font(12.5)).foregroundStyle(p.ink)
                    .padding(.horizontal, 9).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.notesFill))
                Button(action: { send(draft) }) { Text(prompt.sending ? "Mengirim…" : "Kirim ⌘↩") }
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: !draft.isEmpty && !prompt.sending))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.sending)
            }
            Text(prompt.replyLabel(item: m.item, thread: thread, origin: m.origin))
                .font(Theme.font(9.5, .semibold)).foregroundStyle(p.inkSoft).help("Tab tujuan balasan ini")
            if let s = statusText { Text(s).font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).lineLimit(2) }
        }
        .padding(16)
        .background(ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(p.isAnime ? Color(hex: 0x241B45, alpha: 0.95) : Color.white.opacity(0.98))
        })
        .overlay(shape.strokeBorder(p.isAnime ? p.cardStroke : p.accent.opacity(0.45), lineWidth: 1.5))
        .shadow(color: p.shadow.opacity(1.6), radius: 12, x: 0, y: 5)
    }

    var quick: some View {
        FlowRow(spacing: 5) {
            ForEach(choices, id: \.self) { c in
                Button(c.label) { send(c.send) }.buttonStyle(.plain).modifier(PMQuickLook(strong: true)).disabled(prompt.sending)
            }
            ForEach(["Ya", "Tidak", "Lanjut", "Oke"], id: \.self) { g in
                Button(g) { send(g) }.buttonStyle(.plain).modifier(PMQuickLook(strong: false)).disabled(prompt.sending)
            }
        }
    }

    func comic(_ m: PMMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                CaptionBox(text: "Kabar PM!", color: Comic.cyan, size: 15)
                Text(meta(m).uppercased()).font(Comic.title(12)).foregroundStyle(Comic.ink.opacity(0.75))
                Spacer(minLength: 4)
                Button(action: { PMMessagePopup.close() }) { Text("✕") }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 13, tilt: 0)).keyboardShortcut(.cancelAction)
            }
            if !m.title.isEmpty { Text(m.title).font(Comic.handBold(15)).foregroundStyle(Comic.ink).fixedSize(horizontal: false, vertical: true) }
            if !m.body.isEmpty {
                ScrollView(.vertical) {
                    Text(m.body).font(Comic.hand(12.5)).foregroundStyle(Comic.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(260, PromptReplyCard.estimatedHeight(m.body, tabular: false) + 6))
                .padding(7).background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
            }
            if let u = m.url {
                Button("BUKA LINK ↗") { NSWorkspace.shared.open(u) }
                    .buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 13, tilt: -1)).pointingHand().help(u.absoluteString)
            }
            quick
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Balas PM…", text: $draft, axis: .vertical).lineLimit(1...4).focused($focused)
                    .textFieldStyle(.plain).font(Comic.hand(13)).foregroundStyle(Comic.ink)
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(Color.white).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
                Button(action: { send(draft) }) { Text(prompt.sending ? "KIRIM…" : "KIRIM! ⌘↩") }
                    .buttonStyle(StickerButtonStyle(fill: draft.isEmpty ? .white : Comic.red,
                                                    text: draft.isEmpty ? Comic.ink.opacity(0.5) : .white, size: 13, tilt: -2))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || prompt.sending)
            }
            Text(prompt.replyLabel(item: m.item, thread: thread, origin: m.origin))
                .font(Comic.bold(10)).foregroundStyle(Comic.ink.opacity(0.7)).help("Tab tujuan balasan ini")
            if let s = statusText { Text(s.uppercased()).font(Comic.bold(10.5)).foregroundStyle(Comic.ink.opacity(0.7)).lineLimit(2) }
        }
        .padding(14)
        .background(ZStack { Comic.paper; Halftone() })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: 6, y: 6))
    }
}

private struct PMQuickLook: ViewModifier {
    @Environment(\.palette) private var p
    var strong: Bool
    func body(content: Content) -> some View {
        if p.isComic {
            content.font(Comic.title(12)).foregroundStyle(strong ? .white : Comic.ink)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(strong ? Comic.red : Comic.yellow)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.8)).pointingHand()
        } else {
            content.font(Theme.font(11, .bold)).foregroundStyle(strong ? Color.white : p.ink)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(strong ? p.accent : p.chipFill)).pointingHand()
        }
    }
}

// MARK: - Gelembung "PM" di riwayat Prompt Audit

struct PMMessageBubble: View {
    @Environment(\.palette) private var p
    @ObservedObject var msgs = PMMessageStore.shared
    let m: PMMessage

    var body: some View {
        let new = msgs.isNew(m)
        Button(action: { PMMessagePopup.open(m.id) }) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("PM").font(p.isComic ? Comic.title(10.5) : Theme.font(9, .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 4).background(p.isComic ? AnyShapeStyle(Comic.red) : AnyShapeStyle(p.accent),
                                                            in: RoundedRectangle(cornerRadius: p.isComic ? 0 : 4))
                    Text(PromptStore.timeFmt.string(from: m.at)).monospacedDigit()
                    if let i = m.item { Text("#\(i)") }
                    Spacer(minLength: 0)
                    if new { Circle().fill(Color(hex: 0xE5484D)).frame(width: 7, height: 7).help("Belum dibuka") }
                    if m.url != nil { Image(systemName: "link").font(.system(size: 8, weight: .bold)) }
                }
                .font(p.isComic ? Comic.bold(10.5) : Theme.font(9.5, .bold))
                .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
                Text(m.title.isEmpty ? m.body : m.title)
                    .font(p.isComic ? Comic.handBold(10.5) : Theme.font(10.5, .semibold))
                    .foregroundStyle(p.isComic ? Comic.ink : p.ink).lineLimit(2).multilineTextAlignment(.leading)
                if !m.title.isEmpty && !m.body.isEmpty {
                    Text(m.body).font(p.isComic ? Comic.hand(10) : Theme.font(10))
                        .foregroundStyle((p.isComic ? Comic.ink : p.ink).opacity(0.75)).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if p.isComic {
                    Rectangle().fill(Comic.cyan.opacity(new ? 0.45 : 0.22))
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: new ? 2.2 : 1.5))
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.accent.opacity(new ? (p.isAnime ? 0.32 : 0.2) : (p.isAnime ? 0.18 : 0.1)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("Kabar dari PM · klik untuk membaca dan membalas")
    }
}
