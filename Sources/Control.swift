import Foundation
import EventKit

/// Kontrol dari luar (skrip `deskctl`) lewat file di AppPaths.support:
/// - timer-command.json  {"seq":N,"minutes":N,"label":"...","action":"start|pause|reset"}
/// - calendar-queue/*.json  perintah kalender; hasilnya ditulis ke calendar-results/<nama>.json
@MainActor
final class ControlWatcher {
    static let timerURL = AppPaths.support.appendingPathComponent("timer-command.json")
    static let queueDir = AppPaths.support.appendingPathComponent("calendar-queue", isDirectory: true)
    static let resultDir = AppPaths.support.appendingPathComponent("calendar-results", isDirectory: true)

    let timer: TimerStore
    let calendar: CalendarBridge
    private var poller: Timer?
    private var lastTimerMod: Date?
    private var firstPoll = true

    init(timer: TimerStore, eventStore: EKEventStore) {
        self.timer = timer
        self.calendar = CalendarBridge(store: eventStore)
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.queueDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Self.resultDir, withIntermediateDirectories: true)
        poller = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    func poll() {
        pollTimer()
        pollCalendarQueue()
        firstPoll = false
    }

    // MARK: Timer

    private func pollTimer() {
        let mod = (try? FileManager.default.attributesOfItem(atPath: Self.timerURL.path))?[.modificationDate] as? Date
        guard let mod, mod != lastTimerMod else { return }
        lastTimerMod = mod
        guard let data = try? Data(contentsOf: Self.timerURL),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let seq = Self.number(obj["seq"]) ?? mod.timeIntervalSince1970
        let lastSeq = UserDefaults.standard.double(forKey: "timerCommandSeq")
        guard seq > lastSeq else { return }
        UserDefaults.standard.set(seq, forKey: "timerCommandSeq")
        // Saat app baru dibuka, perintah lama (>30 dtk) hanya ditandai, tidak dijalankan ulang.
        if firstPoll && Date().timeIntervalSince(mod) > 30 { return }
        let action = (obj["action"] as? String ?? "start").lowercased()
        let label = (obj["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        switch action {
        case "reset":
            timer.reset()
            if let m = Self.number(obj["minutes"]), m > 0 { timer.set(seconds: min(m, 600) * 60) }
            timer.label = nil
        case "pause":
            timer.pause()
        default:
            if let m = Self.number(obj["minutes"]), m > 0 {
                timer.set(seconds: min(m, 600) * 60)
            }
            timer.label = label
            timer.start()
        }
        DebugLog.write("timer command seq=\(seq) action=\(action)")
    }

    nonisolated static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    // MARK: Calendar

    private func pollCalendarQueue() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: Self.queueDir.path) else { return }
        for name in names.filter({ $0.hasSuffix(".json") }).sorted() {
            let url = Self.queueDir.appendingPathComponent(name)
            var result: [String: Any]
            if let data = try? Data(contentsOf: url),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                result = calendar.handle(obj)
            } else {
                result = ["ok": false, "error": "perintah tidak bisa dibaca"]
            }
            try? fm.removeItem(at: url)
            if let out = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                let tmp = Self.resultDir.appendingPathComponent(".\(name).tmp")
                try? out.write(to: tmp)
                _ = try? fm.replaceItemAt(Self.resultDir.appendingPathComponent(name), withItemAt: tmp)
            }
            DebugLog.write("calendar command \(name) -> \(result)")
        }
    }
}

/// Menulis acara ke kalender "Audit UI" memakai izin Kalender milik Desk Widgets.
@MainActor
final class CalendarBridge {
    /// Nama kalender dari config.json `calendar.name` (default "Audit UI").
    static var calendarTitle: String { AppConfig.shared.value.calendarName }
    static let mapURL = AppPaths.support.appendingPathComponent("calendar-events.json")
    let store: EKEventStore

    init(store: EKEventStore) { self.store = store }

    private var map: [String: String] {
        get {
            guard let d = try? Data(contentsOf: Self.mapURL),
                  let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] else { return [:] }
            return m
        }
        set {
            if let d = try? JSONSerialization.data(withJSONObject: newValue, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: Self.mapURL, options: .atomic)
            }
        }
    }

    static func parseDate(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    func handle(_ cmd: [String: Any]) -> [String: Any] {
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess || status == .writeOnly else {
            return ["ok": false, "error": "Desk Widgets belum punya akses Kalender (status \(status.rawValue)). Izinkan di Pengaturan Sistem › Privasi & Keamanan › Kalender."]
        }
        let op = (cmd["op"] as? String ?? "").lowercased()
        let key = cmd["key"] as? String
        switch op {
        case "add":
            guard let title = cmd["title"] as? String, !title.isEmpty else { return ["ok": false, "error": "title kosong"] }
            let start = Self.parseDate(cmd["start"]) ?? Date()
            let minutes = ControlWatcher.number(cmd["minutes"]) ?? 30
            let (cal, note) = auditCalendar(kind: (cmd["kind"] as? String ?? "audit").lowercased())
            guard let cal else { return ["ok": false, "error": "tidak ada kalender yang bisa ditulis"] }
            // Kalau key sudah punya acara (mis. start diulang), perbarui acara itu.
            // "ifMissing": true → acara yang sudah ada dibiarkan (dipakai `deskctl audit resync`).
            let ev: EKEvent
            if let key, let id = map[key], let existing = store.event(withIdentifier: id) {
                if (cmd["ifMissing"] as? Bool) == true {
                    return ["ok": true, "op": "add", "key": key, "note": "acara sudah ada, dibiarkan"]
                }
                ev = existing
            } else {
                ev = EKEvent(eventStore: store)
                ev.calendar = cal
            }
            ev.title = title
            ev.startDate = start
            // "end" (ISO8601) diutamakan daripada "minutes".
            if let end = Self.parseDate(cmd["end"]) {
                ev.endDate = max(end, start.addingTimeInterval(60))
            } else {
                ev.endDate = start.addingTimeInterval(max(1, minutes) * 60)
            }
            if let notes = cmd["notes"] as? String { ev.notes = notes }
            do {
                try store.save(ev, span: .thisEvent, commit: true)
            } catch {
                return ["ok": false, "error": "gagal menyimpan acara: \(error.localizedDescription)"]
            }
            if let key, let id = ev.eventIdentifier { var m = map; m[key] = id; map = m }
            var r: [String: Any] = ["ok": true, "op": "add", "calendar": ev.calendar.title,
                                    "source": ev.calendar.source?.title ?? "", "eventId": ev.eventIdentifier ?? ""]
            if let key { r["key"] = key }
            if let note { r["note"] = note }
            return r
        case "get":
            guard let key, let id = map[key], let ev = store.event(withIdentifier: id) else {
                return ["ok": false, "error": "acara untuk key '\(key ?? "")' tidak ditemukan"]
            }
            let f = ISO8601DateFormatter()
            f.timeZone = .current
            return ["ok": true, "op": "get", "key": key, "title": ev.title ?? "",
                    "start": f.string(from: ev.startDate), "end": f.string(from: ev.endDate),
                    "calendar": ev.calendar.title, "source": ev.calendar.source?.title ?? ""]
        case "end", "delete":
            guard let key, let id = map[key] else { return ["ok": false, "error": "acara untuk key '\(key ?? "")' tidak ditemukan"] }
            guard let ev = store.event(withIdentifier: id) else {
                var m = map; m[key] = nil; map = m
                return ["ok": false, "error": "acara sudah tidak ada di Kalender"]
            }
            do {
                if op == "delete" {
                    try store.remove(ev, span: .thisEvent, commit: true)
                    var m = map; m[key] = nil; map = m
                } else {
                    let end = Self.parseDate(cmd["end"]) ?? Date()
                    ev.endDate = max(end, ev.startDate.addingTimeInterval(60))
                    try store.save(ev, span: .thisEvent, commit: true)
                }
            } catch {
                return ["ok": false, "error": "gagal: \(error.localizedDescription)"]
            }
            return ["ok": true, "op": op, "key": key]
        default:
            return ["ok": false, "error": "op tidak dikenal: \(op)"]
        }
    }

    /// Kalender per jenis acara, supaya Jadwal menampilkan warna berbeda.
    struct Kind {
        let title: String
        let color: CGColor
    }
    static var kinds: [String: Kind] { [
        "audit": Kind(title: calendarTitle, color: CGColor(red: 0.16, green: 0.71, blue: 0.67, alpha: 1)),          // teal
        "review": Kind(title: calendarTitle + " · Review", color: CGColor(red: 0.20, green: 0.48, blue: 0.96, alpha: 1)), // biru
        "revisi": Kind(title: calendarTitle + " · Revisi", color: CGColor(red: 1.0, green: 0.53, blue: 0.20, alpha: 1)),  // oranye
    ] }

    /// Kalender untuk jenis `kind`: pakai yang sudah ada, atau buat di sumber yang sama dengan "Audit UI"
    /// (kalau belum ada: utamakan "On My Mac", lalu iCloud, lalu sumber kalender default).
    private func auditCalendar(kind: String) -> (EKCalendar?, String?) {
        let spec = Self.kinds[kind] ?? Self.kinds["audit"]!
        let cals = store.calendars(for: .event)
        if let c = cals.first(where: { $0.title == spec.title && $0.allowsContentModifications }) {
            // Sekali saja: "Audit UI" lama (pink) diganti teal supaya beda dari review/revisi.
            // Setelah itu warna yang dipilih pengguna di Kalender dibiarkan.
            let flag = "auditCalendarRecolored"
            if kind == "audit", !UserDefaults.standard.bool(forKey: flag) {
                c.cgColor = spec.color
                do {
                    try store.saveCalendar(c, commit: true)
                    UserDefaults.standard.set(true, forKey: flag)
                } catch {
                    DebugLog.write("recolor \(spec.title) failed: \(error)")
                }
            }
            return (c, nil)
        }
        let sources = store.sources
        let base = cals.first(where: { $0.title == Self.calendarTitle && $0.allowsContentModifications })?.source
        let candidates = [base].compactMap { $0 }
            + sources.filter { $0.sourceType == .local }
            + sources.filter { $0.sourceType == .calDAV && $0.title.lowercased().contains("icloud") }
            + [store.defaultCalendarForNewEvents?.source].compactMap { $0 }
        for src in candidates {
            let c = EKCalendar(for: .event, eventStore: store)
            c.title = spec.title
            c.source = src
            c.cgColor = spec.color
            do {
                try store.saveCalendar(c, commit: true)
                return (c, "kalender '\(spec.title)' dibuat di \(src.title)")
            } catch {
                DebugLog.write("create calendar \(spec.title) in \(src.title) failed: \(error)")
            }
        }
        if let d = store.defaultCalendarForNewEvents {
            return (d, "kalender '\(spec.title)' tidak bisa dibuat; memakai kalender default '\(d.title)'")
        }
        return (nil, nil)
    }
}
