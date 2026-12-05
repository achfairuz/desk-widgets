import AppKit
import SwiftUI

// MARK: - Gerak & animasi widget
//
// Semua animasi di sini satu kali jalan (dipicu aksi: drag, hover, muncul/hilang, ganti tema); tidak ada yang
// berulang terus, jadi CPU tetap diam saat idle. "Reduce motion" di Pengaturan Sistem mematikan semuanya.

enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// nil (tanpa animasi) saat "Reduce motion" aktif.
    static func anim(_ a: Animation) -> Animation? { reduced ? nil : a }

    static let hover = Animation.easeOut(duration: 0.14)
    static let lift = Animation.spring(response: 0.26, dampingFraction: 0.82)
    static let appear = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let value = Animation.easeOut(duration: 0.25)
    static let fadeIn: TimeInterval = 0.22
    static let fadeOut: TimeInterval = 0.16
}

/// "Kunci posisi" (menu bar): widget tidak bisa digeser. Default mati, disimpan di UserDefaults.
enum WidgetLock {
    static let key = "lockPositions"
    /// Hanya selftest: nilai sementara tanpa menulis UserDefaults.
    static var testOverride: Bool?
    static var isOn: Bool {
        get { testOverride ?? UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// Snap kartu ke tepi layar dan ke tepi kartu lain yang berdekatan.
enum WidgetSnap {
    static let threshold: CGFloat = 8
    /// Kartu lain hanya dihitung bila jaraknya di sumbu tegak lurus tidak lebih dari ini.
    static let reach: CGFloat = 48

    struct Result: Equatable {
        var origin: NSPoint
        var snappedX = false
        var snappedY = false
    }

    /// `card`: kartu yang digeser (koordinat layar). Mengembalikan origin baru kartu itu.
    static func snap(_ card: NSRect, screen: NSRect?, others: [NSRect], threshold: CGFloat = threshold) -> Result {
        var xs: [CGFloat] = [], ys: [CGFloat] = []
        if let s = screen { xs += [s.minX, s.maxX]; ys += [s.minY, s.maxY] }
        for o in others {
            let gapY = max(o.minY - card.maxY, card.minY - o.maxY)
            let gapX = max(o.minX - card.maxX, card.minX - o.maxX)
            if gapY <= reach { xs += [o.minX, o.maxX] }
            if gapX <= reach { ys += [o.minY, o.maxY] }
        }
        func best(_ edges: [CGFloat], _ targets: [CGFloat]) -> CGFloat? {
            var d: CGFloat?
            for e in edges { for t in targets where abs(t - e) <= threshold && abs(t - e) < abs(d ?? .infinity) { d = t - e } }
            return d
        }
        var r = Result(origin: card.origin)
        if let dx = best([card.minX, card.maxX], xs) { r.origin.x += dx; r.snappedX = true }
        if let dy = best([card.minY, card.maxY], ys) { r.origin.y += dy; r.snappedY = true }
        return r
    }
}

/// Keadaan gerak satu jendela widget: terangkat saat digeser, dan animasi muncul.
@MainActor
final class WidgetMotion: ObservableObject {
    @Published var lifted = false
    @Published var shown = true
    private(set) var attached = false

    /// Dipanggil saat isi widget masuk ke jendelanya. Hanya jendela widget (bukan popup) yang dianimasikan.
    func attach(_ window: NSWindow?) {
        guard let w = window as? WidgetWindow, w.motion !== self else { return }
        w.motion = self
        attached = true
        replayAppear()
    }

    func setLifted(_ on: Bool) {
        guard lifted != on else { return }
        withAnimation(Motion.anim(Motion.lift)) { lifted = on }
    }

    /// Isi muncul lagi dengan fade + scale (jendela ditampilkan, tema berganti).
    func replayAppear() {
        guard !Motion.reduced else { shown = true; return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { shown = false }
        DispatchQueue.main.async { withAnimation(Motion.appear) { self.shown = true } }
    }

    func disappear() {
        guard !Motion.reduced else { return }
        withAnimation(.easeIn(duration: Motion.fadeOut)) { shown = false }
    }
}

private struct WidgetLiftedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// true selama jendela widget ini sedang digeser (kartu memperbesar bayangannya).
    var widgetLifted: Bool {
        get { self[WidgetLiftedKey.self] }
        set { self[WidgetLiftedKey.self] = newValue }
    }
}

/// Scale + opacity seluruh isi widget menurut `WidgetMotion`.
struct WidgetMotionEffect: ViewModifier {
    @ObservedObject var motion: WidgetMotion
    func body(content: Content) -> some View {
        content
            .environment(\.widgetLifted, motion.lifted)
            .scaleEffect(motion.shown ? (motion.lifted ? 1.015 : 1) : 0.96)
            .opacity(motion.shown ? 1 : 0)
            .background(WindowReader { [weak motion] in motion?.attach($0) })
    }
}

/// Memberi tahu jendela tempat view ini berada (tidak menangkap klik).
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void
    final class V: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let w = window
            DispatchQueue.main.async { [weak self] in self?.onWindow(w) }
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onWindow = onWindow; return v }
    func updateNSView(_ v: V, context: Context) { v.onWindow = onWindow }
}

// MARK: - Jendela: muncul / hilang dengan fade

extension WidgetWindow {
    /// Tampilkan dengan fade (isi ikut scale lewat `WidgetMotion`).
    func fadeIn() {
        fadeToken += 1
        guard !Motion.reduced else { alphaValue = 1; orderFrontRegardless(); return }
        if !isVisible { alphaValue = 0 }
        orderFrontRegardless()
        motion?.replayAppear()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.fadeIn
            animator().alphaValue = 1
        }
    }

    /// Sembunyikan dengan fade; `then` dijalankan setelah jendela benar-benar hilang (kecuali dibatalkan `fadeIn`).
    func fadeOut(then: (() -> Void)? = nil) {
        fadeToken += 1
        let token = fadeToken
        guard isVisible, !Motion.reduced else { orderOut(nil); alphaValue = 1; then?(); return }
        motion?.disappear()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.fadeOut
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fadeToken == token else { return }
                self.orderOut(nil)
                self.alphaValue = 1
                then?()
            }
        })
    }
}

// MARK: - Pegangan drag

/// View AppKit yang menggeser jendelanya sendiri (tanpa `performDrag`), supaya bisa snap, dikunci, dan memberi
/// efek "terangkat". Dengan `onClick`: klik tanpa menggeser = aksi (kartu herdr).
final class DragHandleView: NSView {
    var onClick: (() -> Void)?
    var onHover: ((Bool) -> Void)?

    /// Posisi mouse di layar; diganti di selftest.
    static var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// Jarak minimal sebelum dianggap menggeser (di bawah ini = klik).
    static let slop: CGFloat = 3

    private var start: (mouse: NSPoint, origin: NSPoint)?
    private var dragging = false
    private var inside = false
    private var cursorPushed = false
    private var lastSnap = (x: false, y: false)

    private var idleCursor: NSCursor {
        if onClick != nil { return .pointingHand }
        return WidgetLock.isOn ? .arrow : .openHand
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !inside else { return }
        inside = true
        onHover?(true)
        if !cursorPushed { idleCursor.push(); cursorPushed = true }
    }

    override func mouseExited(with event: NSEvent) {
        guard !dragging else { inside = false; return }   // selesai drag yang membereskan kursor
        leave()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endDrag(); leave() }
    }

    private func leave() {
        if inside { inside = false; onHover?(false) }
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
    }

    override func mouseDown(with event: NSEvent) {
        guard let w = window else { return }
        if onClick == nil { w.makeKey() }
        start = (Self.mouseLocation(), w.frame.origin)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = window, let s = start, !WidgetLock.isOn else { return }
        let m = Self.mouseLocation()
        let dx = m.x - s.mouse.x, dy = m.y - s.mouse.y
        if !dragging {
            guard abs(dx) >= Self.slop || abs(dy) >= Self.slop else { return }
            dragging = true
            lastSnap = (false, false)
            (w as? WidgetWindow)?.motion?.setLifted(true)
        }
        NSCursor.closedHand.set()
        var origin = NSPoint(x: s.origin.x + dx, y: s.origin.y + dy)
        // ⌘ ditahan = geser bebas tanpa snap.
        if !event.modifierFlags.contains(.command) {
            let pad = Theme.shadowPad
            let card = NSRect(origin: origin, size: w.frame.size).insetBy(dx: pad, dy: pad)
            let screen = (NSScreen.screens.first { $0.frame.contains(m) } ?? w.screen)?.visibleFrame
            let others = NSApp.windows.compactMap { o -> NSRect? in
                guard o !== w, o.isVisible, o is WidgetWindow else { return nil }
                return o.frame.insetBy(dx: pad, dy: pad)
            }
            let r = WidgetSnap.snap(card, screen: screen, others: others)
            origin = NSPoint(x: r.origin.x - pad, y: r.origin.y - pad)
            if (r.snappedX && !lastSnap.x) || (r.snappedY && !lastSnap.y) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            lastSnap = (r.snappedX, r.snappedY)
        }
        w.setFrameOrigin(origin)   // didMoveNotification → posisi disimpan per tema (App.swift)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = dragging
        let hadStart = start != nil
        endDrag()
        if wasDragging {
            if inside { idleCursor.set() } else { leave() }
        } else if hadStart, let onClick, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
    }

    private func endDrag() {
        start = nil
        guard dragging else { return }
        dragging = false
        (window as? WidgetWindow)?.motion?.setLifted(false)
    }
}

/// Area yang bisa di-drag untuk menggeser jendela widget. Pasang sebagai `.overlay` di atas teks/hiasan (klik di
/// teks SwiftUI tidak sampai ke view AppKit di `.background`), atau di belakang isi kartu untuk area kosongnya.
struct DragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleView { DragHandleView() }
    func updateNSView(_ nsView: DragHandleView, context: Context) {}
}

/// Lapisan klik + drag: klik tanpa menggeser = aksi; menggeser = memindah jendela.
struct ClickOrDragArea: NSViewRepresentable {
    var onClick: () -> Void
    var onHover: (Bool) -> Void
    func makeNSView(context: Context) -> DragHandleView {
        let v = DragHandleView(); v.onClick = onClick; v.onHover = onHover; return v
    }
    func updateNSView(_ v: DragHandleView, context: Context) { v.onClick = onClick; v.onHover = onHover }
}

// MARK: - Hover

/// Pelacak hover tanpa menangkap klik dan tanpa mengganti kursor; aktif juga saat app tidak aktif.
struct HoverSense: NSViewRepresentable {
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
        override func mouseEntered(with event: NSEvent) { set(true) }
        override func mouseExited(with event: NSEvent) { set(false) }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { set(false) }
        }
        private func set(_ on: Bool) {
            guard inside != on else { return }
            inside = on; onHover(on)
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onHover = onHover; return v }
    func updateNSView(_ v: V, context: Context) { v.onHover = onHover }
}

extension View {
    /// `hover` mengikuti posisi mouse, berubah dengan animasi pendek.
    func trackHover(_ hover: Binding<Bool>) -> some View {
        background(HoverSense { on in withAnimation(Motion.anim(Motion.hover)) { hover.wrappedValue = on } })
    }

    /// Sorotan halus saat hover untuk baris daftar.
    func hoverRow(_ fill: Color, radius: CGFloat = 8) -> some View { modifier(HoverRow(fill: fill, radius: radius)) }
}

private struct HoverRow: ViewModifier {
    let fill: Color
    let radius: CGFloat
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill).opacity(hover ? 1 : 0)
                .padding(.horizontal, -4).padding(.vertical, -2))
            .trackHover($hover)
    }
}
