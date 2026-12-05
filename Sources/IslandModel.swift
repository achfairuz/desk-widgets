import AppKit
import SwiftUI

// MARK: - Dynamic Island: aturan (tanpa UI, diuji `--selftest island`)
//
// Pil hitam di tengah atas layar utama (menyatu dengan notch bila ada). Tiga keadaan:
// - kompak  : diam; kiri = tugas berjalan (atau timer / jadwal), kanan = sisa timer atau jam. Tanpa isi = pil kecil.
// - melebar : kejadian baru, beberapa detik lalu kembali kompak. Pertanyaan/izin PM dan agent yang menunggu tetap
//             melebar sampai ditangani (atau diabaikan dari kartu besar).
// - besar   : hover atau klik; kartu detail. Keluar hover = kembali kompak.
// Semua data dari store/watcher yang sudah ada (IslandCenter berlangganan @Published-nya); tidak ada polling baru.

enum IslandMode: String, CaseIterable {
    case compact, expanded, large
    var title: String {
        switch self {
        case .compact: return "kompak"
        case .expanded: return "melebar"
        case .large: return "besar"
        }
    }
}

enum IslandKind: String, CaseIterable {
    case timerDone, taskStatus, pmMessage, pmDialog, agent, conflict, schedule

    /// Tetap melebar sampai ditangani (bukan hilang sendiri setelah beberapa detik).
    var sticky: Bool { self == .pmDialog || self == .agent }
    /// Hanya profil developer (terhubung ke PM / agent / GitHub).
    var developerOnly: Bool { [.pmMessage, .pmDialog, .agent, .conflict].contains(self) }

    var symbol: String {
        switch self {
        case .timerDone: return "bell.fill"
        case .taskStatus: return "checklist"
        case .pmMessage: return "bubble.left.fill"
        case .pmDialog: return "questionmark.bubble.fill"
        case .agent: return "hand.raised.fill"
        case .conflict: return "arrow.triangle.merge"
        case .schedule: return "calendar"
        }
    }
}

/// Satu kejadian / peringatan yang ditampilkan island.
struct IslandEvent: Identifiable, Equatable {
    /// Kunci unik (juga untuk "abaikan").
    let id: String
    let kind: IslandKind
    var title: String
    var detail: String
    /// Id untuk aksi: id pesan PM, id alert agent, kunci PR, id tugas.
    var target: String? = nil
}

/// Keadaan timer yang relevan untuk island.
struct IslandTimer: Equatable {
    var running: Bool
    var remaining: Double
    var total: Double
    var finished: Bool

    /// Berjalan, atau dijeda di tengah jalan.
    var active: Bool { running || (!finished && remaining > 0.5 && remaining < total - 0.5) }
    var seconds: Int { Int(remaining.rounded(.up)) }
    var text: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }
}

/// Acara kalender berikutnya hari ini (pengingat jadwal, profil marketing/design).
struct IslandUpcoming: Equatable {
    let id: String
    let title: String
    let start: Date
}

enum IslandLeft: Equatable {
    case none
    case task(id: String, title: String, count: Int, revision: Bool)
    case timer
    case schedule(title: String, start: Date)
}

enum IslandRight: Equatable {
    case none
    case timer(seconds: Int, running: Bool)
    case clock
}

@MainActor
enum IslandRules {
    /// Lama melebar untuk kejadian biasa.
    nonisolated static let expandSeconds: TimeInterval = 4
    /// Pengingat jadwal: acara yang mulai dalam 10 menit ini.
    static let scheduleLead: TimeInterval = 10 * 60
    /// Jadwal ditampilkan di kiri pil kompak bila mulai dalam 1 jam.
    static let scheduleCompactWindow: TimeInterval = 60 * 60
    /// Baris peringatan maksimal di kartu besar.
    nonisolated static let maxAlertRows = 4

    /// Jenis kejadian yang tampil di profil ini. Developer: semua kecuali pengingat jadwal (dia punya PM/agent);
    /// marketing/design: timer, tugas manual, jadwal, tanpa PM/agent/PR.
    static func allows(_ k: IslandKind, _ p: ProfileKind) -> Bool {
        if k == .schedule { return !p.isDeveloper }
        return p.isDeveloper || !k.developerOnly
    }

    static func mode(hover: Bool, pinned: Bool, sticky: [IslandEvent], transientUntil: Date?, now: Date) -> IslandMode {
        if hover || pinned { return .large }
        if !sticky.isEmpty { return .expanded }
        if let u = transientUntil, now < u { return .expanded }
        return .compact
    }

    // MARK: Isi kompak

    static func compact(running: [AuditItem], timer: IslandTimer, next: IslandUpcoming?, profile: ProfileKind,
                        now: Date) -> (left: IslandLeft, right: IslandRight) {
        var left = IslandLeft.none
        if let t = running.first {
            left = .task(id: t.id, title: t.task, count: running.count, revision: t.isRevision)
        } else if !profile.isDeveloper, let n = next, n.start > now, n.start.timeIntervalSince(now) <= scheduleCompactWindow {
            left = .schedule(title: n.title, start: n.start)
        } else if timer.active {
            left = .timer
        }
        let right: IslandRight = timer.active ? .timer(seconds: timer.seconds, running: timer.running)
            : (left == .none ? .none : .clock)
        return (left, right)
    }

    // MARK: Kejadian baru (selisih keadaan lama → baru)

    static func taskEvents(old: [AuditItem], new: [AuditItem]) -> [IslandEvent] {
        var before: [String: String] = [:]
        for it in old where before[it.id] == nil { before[it.id] = it.status }
        return new.compactMap { it in
            guard let s = before[it.id], s != it.status else { return nil }
            return IslandEvent(id: "task:\(it.id):\(it.status)", kind: .taskStatus, title: "#\(it.id) \(it.task)",
                               detail: "\(StatusColor.label(s)) → \(StatusColor.label(it.status))", target: it.id)
        }
    }

    static func messageEvents(known: Set<String>, messages: [PMMessage]) -> [IslandEvent] {
        messages.filter { !known.contains($0.id) }.map { m in
            let title = m.kind == "reply" ? "Balasan PM" : (m.title.isEmpty ? "Kabar PM" : "PM · \(m.title)")
            let body = m.body.isEmpty ? m.title : m.body
            return IslandEvent(id: "pm:\(m.id)", kind: .pmMessage, title: title,
                               detail: PMReplyParser.snippet(body, max: 90), target: m.id)
        }
    }

    static func conflictEvents(old: [String: [String]], new: [String: [String]]) -> [IslandEvent] {
        var out: [IslandEvent] = []
        for item in new.keys.sorted() {
            for pr in new[item] ?? [] where !(old[item] ?? []).contains(pr) {
                out.append(IslandEvent(id: "conflict:\(item):\(pr)", kind: .conflict, title: "PR konflik",
                                       detail: "#\(item) · \(AuditDetail.prLabel(pr)) — rebase dulu", target: pr))
            }
        }
        return out
    }

    static func timerEvent(wasFinished: Bool, finished: Bool, label: String?, total: Double, now: Date) -> IslandEvent? {
        guard finished, !wasFinished else { return nil }
        let len = total >= 60 ? "\(Int((total / 60).rounded())) menit" : "\(Int(total)) detik"
        return IslandEvent(id: "timer:\(Int(now.timeIntervalSince1970))", kind: .timerDone, title: "Waktu habis!",
                           detail: label.map { "\($0) · \(len)" } ?? "Timer \(len) selesai")
    }

    /// Acara berikutnya hari ini (bukan seharian).
    static func nextUpcoming(_ events: [TimelineEvent], now: Date) -> IslandUpcoming? {
        let cal = Calendar.current
        return events.filter { !$0.allDay && $0.start > now && cal.isDate($0.start, inSameDayAs: now) }
            .min { $0.start < $1.start }
            .map { IslandUpcoming(id: $0.id, title: $0.displayTitle, start: $0.start) }
    }

    static func scheduleEvent(_ next: IslandUpcoming?, now: Date, notified: Set<String>) -> IslandEvent? {
        guard let n = next, n.start > now, n.start.timeIntervalSince(now) <= scheduleLead, !notified.contains(n.id) else { return nil }
        let mins = max(1, Int((n.start.timeIntervalSince(now) / 60).rounded(.up)))
        return IslandEvent(id: "schedule:\(n.id)", kind: .schedule, title: "Jadwal \(mins) menit lagi",
                           detail: "\(AuditStore.timeFmt.string(from: n.start)) · \(n.title)", target: n.id)
    }

    // MARK: Peringatan yang masih ada (daftar di kartu besar)

    /// Pertanyaan/izin PM + agent yang menunggu (lengket). Kosong di luar developer.
    static func stickyEvents(dialog: PMDialog?, agents: [AgentAlert], profile: ProfileKind) -> [IslandEvent] {
        guard profile.isDeveloper else { return [] }
        var out: [IslandEvent] = []
        if let d = dialog {
            let detail = d.kind == .permission ? ([d.title, d.body.first].compactMap { $0 }.joined(separator: " · ")) : d.question
            out.append(IslandEvent(id: "dialog:\(d.signature)", kind: .pmDialog,
                                   title: d.kind == .permission ? "PM butuh izin" : "PM butuh jawaban",
                                   detail: detail.isEmpty ? d.question : detail))
        }
        for a in agents where !a.dismissed {
            out.append(IslandEvent(id: "agent:\(a.id)", kind: .agent, title: "\(a.agent.isEmpty ? "Agent" : a.agent) · \(a.kindLabel)",
                                   detail: a.whereText.isEmpty ? (a.snippet.first ?? "menunggu kamu") : a.whereText, target: a.id))
        }
        return out
    }

    /// PR konflik untuk tugas yang masih dipantau (review / menunggu-pr).
    static func conflictAlerts(_ items: [AuditItem], _ conflicts: (AuditItem) -> [String]) -> [IslandEvent] {
        items.flatMap { it in
            conflicts(it).map { pr in
                IslandEvent(id: "conflict:\(it.id):\(pr)", kind: .conflict, title: "PR konflik · \(AuditDetail.prLabel(pr))",
                            detail: "#\(it.id) \(it.task)", target: pr)
            }
        }
    }
}

// MARK: - Geometri

/// Layar tempat island berada (layar utama = layar menu bar).
struct IslandScreen: Equatable {
    var frame: NSRect
    /// Tinggi menu bar (0 bila disembunyikan otomatis).
    var menuBarHeight: CGFloat
    /// Ukuran notch; nil = layar tanpa notch.
    var notch: NSSize?
    /// Titik tengah notch (koordinat layar); nil = tengah layar.
    var notchMidX: CGFloat?

    static func of(_ s: NSScreen) -> IslandScreen {
        var notch: NSSize?
        var mid: CGFloat?
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            let w = s.frame.width - l.width - r.width
            if w > 0 {
                notch = NSSize(width: w, height: s.safeAreaInsets.top)
                mid = s.frame.minX + l.width + w / 2
            }
        }
        return IslandScreen(frame: s.frame, menuBarHeight: max(0, s.frame.maxY - s.visibleFrame.maxY), notch: notch, notchMidX: mid)
    }
}

/// Ukuran pil + radius sudut (atas 0 = menempel ke tepi layar / notch).
struct IslandSize: Equatable {
    var width: CGFloat
    var height: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
}

enum IslandGeometry {
    /// Lebar isi kompak di kiri dan kanan notch.
    static let side: CGFloat = 78
    /// Jarak pil dari bawah menu bar (layar tanpa notch).
    static let gap: CGFloat = 6
    /// Ruang transparan di samping/bawah pil untuk bayangan.
    static let shadowPad: CGFloat = 14
    /// Tinggi baris kejadian saat melebar.
    static let bannerHeight: CGFloat = 52

    static func size(_ mode: IslandMode, empty: Bool, screen: IslandScreen, largeHeight: CGFloat) -> IslandSize {
        if let n = screen.notch {
            switch mode {
            case .compact:
                return empty ? IslandSize(width: n.width, height: n.height, topRadius: 0, bottomRadius: 10)
                             : IslandSize(width: n.width + side * 2, height: n.height, topRadius: 0, bottomRadius: 12)
            case .expanded:
                return IslandSize(width: max(n.width + side * 2 + 60, 380), height: n.height + bannerHeight, topRadius: 0, bottomRadius: 24)
            case .large:
                return IslandSize(width: max(n.width + side * 2 + 60, 420), height: n.height + largeHeight, topRadius: 0, bottomRadius: 30)
            }
        }
        switch mode {
        case .compact:
            return empty ? IslandSize(width: 96, height: 24, topRadius: 12, bottomRadius: 12)
                         : IslandSize(width: 236, height: 32, topRadius: 16, bottomRadius: 16)
        case .expanded:
            return IslandSize(width: 380, height: bannerHeight + 8, topRadius: 30, bottomRadius: 30)
        case .large:
            return IslandSize(width: 420, height: largeHeight + 10, topRadius: 30, bottomRadius: 30)
        }
    }

    /// Pil dalam koordinat layar: tengah atas. Notch: menempel ke tepi atas layar, berpusat di notch.
    static func pillRect(_ s: IslandSize, screen: IslandScreen) -> NSRect {
        let mid = screen.notchMidX ?? screen.frame.midX
        let top = screen.notch != nil ? screen.frame.maxY : screen.frame.maxY - screen.menuBarHeight - gap
        // Poin utuh: jendela diletakkan di koordinat bulat (tanpa ini pil bergeser setengah poin dari notch).
        return NSRect(x: (mid - s.width / 2).rounded(), y: (top - s.height).rounded(), width: s.width, height: s.height)
    }

    /// Bingkai panel: pil + ruang bayangan di samping dan bawah (atas rata dengan pil).
    static func panelFrame(_ pill: NSRect) -> NSRect {
        NSRect(x: pill.minX - shadowPad, y: pill.minY - shadowPad, width: pill.width + shadowPad * 2, height: pill.height + shadowPad)
    }

    // Tinggi bagian kartu besar (IslandLargeView memakai angka yang sama).
    static let largePad: CGFloat = 14
    static let largeSpacing: CGFloat = 10
    static let taskHeight: CGFloat = 50
    static let timerHeight: CGFloat = 40
    static let infoHeight: CGFloat = 42
    static let alertHeader: CGFloat = 16
    static let alertRow: CGFloat = 30

    /// Tinggi isi kartu besar (di bawah notch bila ada).
    static func largeHeight(info: Bool, alerts: Int) -> CGFloat {
        var parts: [CGFloat] = [taskHeight, timerHeight]
        if info { parts.append(infoHeight) }
        if alerts > 0 {
            let rows = min(alerts, IslandRules.maxAlertRows) + (alerts > IslandRules.maxAlertRows ? 1 : 0)
            parts.append(alertHeader + CGFloat(rows) * alertRow)
        }
        return parts.reduce(0, +) + largeSpacing * CGFloat(parts.count - 1) + largePad * 2
    }
}
