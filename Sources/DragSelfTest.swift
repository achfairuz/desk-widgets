import AppKit
import SwiftUI

// MARK: - `DeskWidgets --selftest drag`
//
// Uji regresi "widget tidak bisa digeser". Jendela uji berada di luar layar (-20000, -20000) dan mouse sungguhan
// tidak disentuh:
// 1. aturan snap (tepi layar, tepi kartu lain, ambang 8pt);
// 2. hit-test: di setiap tema, klik di header / caption kartu harus sampai ke DragHandleView (dulu ditangkap
//    NSHostingView sehingga drag tidak pernah dimulai);
// 3. event mouse buatan lewat NSWindow.sendEvent (jalur AppKit yang sama dengan klik asli): jendela ikut bergeser,
//    efek "terangkat" hidup lalu mati, "Kunci posisi" menahan, dan tombol SwiftUI di kartu tetap bisa diklik.
// Widget Jadwal dan Emulator tidak ikut (Kalender macOS / adb); keduanya memakai WidgetCard / ComicPanel yang sama.
@MainActor
enum DragSelfTest {
    private static var failed = 0

    private static func check(_ ok: Bool, _ what: String) {
        if !ok { failed += 1 }
        print("\(ok ? "ok  " : "GAGAL") \(what)")
    }

    static func run() -> Int32 {
        failed = 0
        NSApplication.shared.setActivationPolicy(.prohibited)
        snapRules()
        hitTests()
        dragEvents()
        print(failed == 0 ? "drag: semua lulus" : "drag: \(failed) GAGAL")
        return failed == 0 ? 0 : 1
    }

    // MARK: 1. Snap

    private static func snapRules() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let card = NSRect(x: 5, y: 300, width: 300, height: 200)
        var r = WidgetSnap.snap(card, screen: screen, others: [])
        check(r.origin == NSPoint(x: 0, y: 300) && r.snappedX && !r.snappedY, "snap: 5pt dari tepi kiri layar → menempel")
        r = WidgetSnap.snap(card.offsetBy(dx: 4, dy: 0), screen: screen, others: [])
        check(r.origin.x == 9 && !r.snappedX, "snap: 9pt dari tepi → tidak snap")
        r = WidgetSnap.snap(NSRect(x: 1134, y: 706, width: 300, height: 200), screen: screen, others: [])
        check(r.origin == NSPoint(x: 1140, y: 700), "snap: pojok kanan atas layar (dua sumbu)")
        let other = NSRect(x: 400, y: 300, width: 200, height: 200)
        r = WidgetSnap.snap(NSRect(x: 606, y: 304, width: 100, height: 100), screen: screen, others: [other])
        check(r.origin == NSPoint(x: 600, y: 300), "snap: menempel ke tepi kanan + rata bawah kartu lain")
        r = WidgetSnap.snap(NSRect(x: 403, y: 520, width: 100, height: 100), screen: screen, others: [other])
        check(r.origin.x == 400 && r.origin.y == 520, "snap: rata kiri dengan kartu di bawahnya, sumbu y bebas")
        r = WidgetSnap.snap(NSRect(x: 403, y: 700, width: 100, height: 100), screen: screen, others: [other])
        check(r.origin.x == 403, "snap: kartu yang jauh (>48pt) diabaikan")
    }

    // MARK: Jendela offscreen

    private struct Fixture {
        let window: WidgetWindow
        let host: NSView
        let motion: WidgetMotion?
    }

    private static let timer = TimerStore()

    private static func widgets() -> [(String, AnyView)] {
        let audit = AuditStore(), notes = NotesStore(), prompt = PromptStore(), herdr = HerdrStore()
        herdr.stop()
        return [
            ("timer", AnyView(TimerWidget(store: timer))), ("notes", AnyView(NotesWidget(store: notes))),
            ("audit", AnyView(AuditWidget(store: audit))), ("prompt", AnyView(PromptWidget(store: prompt, audit: audit))),
            ("calendar", AnyView(CalendarWidget(audit: audit))), ("herdr", AnyView(HerdrWidget(store: herdr))),
        ]
    }

    private static func mount(_ id: String, _ view: AnyView, _ kind: ThemeKind) -> Fixture {
        let spec = Layouts.spec(id, kind)
        let pad = Theme.shadowPad
        let size = NSSize(width: spec.cardSize.width + pad * 2, height: spec.cardSize.height + pad * 2)
        let w = WidgetWindow(id: id, size: size)
        w.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let motion = WidgetMotion()
        let root = view.frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.palette, kind.palette)
            .modifier(WidgetMotionEffect(motion: motion))
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        w.contentView = host
        w.appearance = NSAppearance(named: kind == .anime ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        return Fixture(window: w, host: host, motion: motion)
    }

    private static func handles(_ v: NSView) -> [DragHandleView] {
        (v as? DragHandleView).map { [$0] } ?? [] + v.subviews.flatMap(handles)
    }

    /// Titik di kartu: x pecahan lebar kartu, y = pt dari tepi atas kartu → koordinat jendela.
    private static func point(_ f: Fixture, fx: CGFloat, fromTop: CGFloat) -> NSPoint {
        let pad = Theme.shadowPad
        return NSPoint(x: pad + (f.window.frame.width - pad * 2) * fx, y: f.window.frame.height - pad - fromTop)
    }

    // MARK: 2. Hit-test

    private static func hitTests() {
        for kind in ThemeKind.allCases {
            for (id, view) in widgets() {
                let f = mount(id, view, kind)
                defer { f.window.contentView = nil }
                let hs = handles(f.host)
                guard !hs.isEmpty else { check(false, "\(kind.rawValue)/\(id): tidak ada pegangan drag"); continue }
                // Pegangan terkecil = header / caption (atau seluruh kartu herdr): klik di tengahnya harus sampai ke situ.
                let small = hs.min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }!
                let c = small.convert(NSPoint(x: small.bounds.midX, y: small.bounds.midY), to: nil)
                check(f.host.hitTest(c) is DragHandleView, "\(kind.rawValue)/\(id): klik di pegangan (\(Int(small.bounds.width))×\(Int(small.bounds.height))) sampai ke DragHandleView")
                if kind != .comic, id != "herdr" {
                    let strip = [0.1, 0.5, 0.9].allSatisfy { f.host.hitTest(point(f, fx: $0, fromTop: 27)) is DragHandleView }
                    check(strip, "\(kind.rawValue)/\(id): seluruh lebar header bisa digeser")
                    let edge = f.host.hitTest(point(f, fx: 0.5, fromTop: 6)) is DragHandleView
                    check(edge, "\(kind.rawValue)/\(id): tepi kosong kartu bisa digeser")
                }
            }
        }
    }

    // MARK: 3. Event mouse buatan

    /// Event lewat NSWindow.sendEvent: jalur AppKit yang sama dengan klik asli (hitTest → mouseDown → gesture SwiftUI).
    /// Jendela harus sudah di-orderFront (di luar layar), kalau tidak AppKit mengabaikannya.
    private static func send(_ f: Fixture, _ type: NSEvent.EventType, _ p: NSPoint) {
        guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: f.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                         pressure: type == .leftMouseUp ? 0 : 1) else { return }
        f.window.sendEvent(e)
    }

    private static func dragEvents() {
        let realMouse = DragHandleView.mouseLocation
        defer { DragHandleView.mouseLocation = realMouse; WidgetLock.testOverride = nil }
        WidgetLock.testOverride = false
        var mouse = NSPoint(x: 500, y: 500)
        DragHandleView.mouseLocation = { mouse }
        timer.askedNotif = true     // uji tidak boleh memunculkan izin notifikasi

        for kind in ThemeKind.allCases {
            let f = mount("timer", AnyView(TimerWidget(store: timer)), kind)
            f.window.orderFrontRegardless()     // di (-20000, -20000): tidak terlihat
            defer { f.window.orderOut(nil); f.window.contentView = nil }
            let name = kind.rawValue
            let hs = handles(f.host)
            guard let small = hs.min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else {
                check(false, "\(name): tidak ada pegangan"); continue
            }
            let grab = small.convert(NSPoint(x: small.bounds.midX, y: small.bounds.midY), to: nil)
            let o0 = f.window.frame.origin

            // Geser 120, -70.
            mouse = NSPoint(x: 500, y: 500)
            send(f, .leftMouseDown, grab)
            mouse = NSPoint(x: 501, y: 500)
            send(f, .leftMouseDragged, grab)
            check(f.window.frame.origin == o0, "\(name): gerakan 1pt belum menggeser (ambang klik)")
            mouse = NSPoint(x: 620, y: 430)
            send(f, .leftMouseDragged, grab)
            let o1 = f.window.frame.origin
            check(o1 == NSPoint(x: o0.x + 120, y: o0.y - 70), "\(name): drag header memindah jendela (\(Int(o1.x - o0.x)), \(Int(o1.y - o0.y)))")
            check(f.motion?.lifted == true || Motion.reduced, "\(name): kartu terangkat selama drag")
            send(f, .leftMouseUp, grab)
            check(f.motion?.lifted == false, "\(name): kartu turun setelah dilepas")

            // Kunci posisi.
            WidgetLock.testOverride = true
            mouse = NSPoint(x: 500, y: 500)
            send(f, .leftMouseDown, grab)
            mouse = NSPoint(x: 700, y: 700)
            send(f, .leftMouseDragged, grab)
            send(f, .leftMouseUp, grab)
            check(f.window.frame.origin == o1, "\(name): \"Kunci posisi\" menahan jendela")
            WidgetLock.testOverride = false

            // Tombol SwiftUI di kartu tetap menerima klik: cari tombol menit (15) di kolom tengah.
            timer.setMinutes(25)
            var clicked = false
            var y: CGFloat = 60
            while y < f.window.frame.height - 60, !clicked {
                let p = point(f, fx: 0.5, fromTop: y)
                if !(f.host.hitTest(p) is DragHandleView) {
                    send(f, .leftMouseDown, p); send(f, .leftMouseUp, p)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    clicked = timer.minutesSetting == 15
                }
                y += 5
            }
            check(clicked && !timer.running, "\(name): tombol \"15\" di kartu tetap bisa diklik")
            check(f.window.frame.origin == o1, "\(name): klik tombol tidak menggeser jendela")
        }

        // herdr: klik tanpa menggeser tidak memindah jendela; menggeser memindah.
        let herdr = HerdrStore(); herdr.stop()
        let f = mount("herdr", AnyView(HerdrWidget(store: herdr)), .anime)
        f.window.orderFrontRegardless()
        defer { f.window.orderOut(nil); f.window.contentView = nil }
        let mid = NSPoint(x: f.window.frame.width / 2, y: f.window.frame.height / 2)
        let o0 = f.window.frame.origin
        mouse = NSPoint(x: 300, y: 300)
        send(f, .leftMouseDown, mid)
        mouse = NSPoint(x: 340, y: 320)
        send(f, .leftMouseDragged, mid)
        send(f, .leftMouseUp, mid)
        check(f.window.frame.origin == NSPoint(x: o0.x + 40, y: o0.y + 20) && !herdr.busy, "herdr: menggeser memindah jendela tanpa membuka herdr")
    }
}
