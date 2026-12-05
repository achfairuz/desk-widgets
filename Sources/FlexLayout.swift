import AppKit
import SwiftUI

// MARK: - Tata letak fleksibel
//
// - FlowLayout: deret chip yang melipat UTUH ke baris berikut (chip tidak pernah dipecah per huruf).
// - Ukuran kartu: pengguna bisa menarik sudut kanan bawah kartu (CardResizeGrip). Ukuran disimpan per profil + tema
//   di UserDefaults `size.<…>` (pasangan kunci posisi `pos.<…>`, lihat Layouts.sizeKey), dibatasi min/maks yang
//   wajar, dan dikunci oleh "Kunci posisi" (WidgetLock). "Reset posisi" juga mengembalikan ukuran bawaan.

/// Deret view yang melipat ke baris berikutnya bila tidak muat. Setiap anak diukur dengan ukuran idealnya
/// (`.unspecified`), jadi teks di dalamnya tetap satu baris; anak yang lebih lebar dari baris dipotong ke lebar baris.
struct FlowLayout: Layout {
    var spacing: CGFloat = 5
    var lineSpacing: CGFloat = 5

    private func rows(_ maxWidth: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (i, v) in subviews.enumerated() {
            var s = v.sizeThatFits(.unspecified)
            s.width = min(s.width, maxWidth)
            if x > 0, x + spacing + s.width > maxWidth {
                rows.append([])
                x = 0
            }
            x += (x > 0 ? spacing : 0) + s.width
            rows[rows.count - 1].append((i, s))
        }
        return rows.filter { !$0.isEmpty }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rs = rows(maxWidth, subviews)
        let width = rs.map { r in r.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(r.count - 1, 0)) }.max() ?? 0
        let height = rs.map { r in r.map(\.1.height).max() ?? 0 }.reduce(0, +) + lineSpacing * CGFloat(max(rs.count - 1, 0))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for r in rows(bounds.width, subviews) {
            let h = r.map(\.1.height).max() ?? 0
            var x = bounds.minX
            for (i, s) in r {
                subviews[i].place(at: CGPoint(x: x, y: y + (h - s.height) / 2), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: s.width, height: s.height))
                x += s.width + spacing
            }
            y += h + lineSpacing
        }
    }
}

/// Lebar area isi widget (diisi lewat `.measureWidth`), untuk memilih tata letak ringkas / lengkap.
private struct ContentWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension View {
    /// Ukur lebar view ini ke `width` (tanpa memengaruhi tata letak).
    func measureWidth(_ width: Binding<CGFloat>) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: ContentWidthKey.self, value: g.size.width) })
            .onPreferenceChange(ContentWidthKey.self) { w in
                if abs(w - width.wrappedValue) > 0.5 { width.wrappedValue = w }
            }
    }
}

// MARK: - Ukuran kartu

extension Layouts {
    /// Batas ukuran kartu (tanpa bayangan). Minimum tidak pernah lebih besar dari ukuran bawaan widget itu
    /// (mis. kartu herdr yang pendek).
    static let minCard = NSSize(width: 220, height: 140)
    static let maxCard = NSSize(width: 1200, height: 1100)

    /// Kunci ukuran tersimpan: pasangan `posKey` dengan awalan `size.` (`size.audit`, `size.design.comic.kpi`).
    static func sizeKey(_ id: String, _ kind: ThemeKind, _ profile: ProfileKind = .developer) -> String {
        "size." + posKey(id, kind, profile).dropFirst("pos.".count)
    }

    static func clampCard(_ s: NSSize, default d: NSSize, screen: NSRect? = nil) -> NSSize {
        var maxW = maxCard.width, maxH = maxCard.height
        if let screen {
            maxW = min(maxW, screen.width - Theme.shadowPad * 2)
            maxH = min(maxH, screen.height - Theme.shadowPad * 2)
        }
        let minW = min(minCard.width, d.width), minH = min(minCard.height, d.height)
        return NSSize(width: (min(max(s.width, minW), max(maxW, minW))).rounded(),
                      height: (min(max(s.height, minH), max(maxH, minH))).rounded())
    }

    /// Ukuran kartu efektif: ukuran tersimpan (dibatasi) atau bawaan layout.
    static func cardSize(_ spec: WidgetSpec, _ kind: ThemeKind, _ profile: ProfileKind,
                         defaults: UserDefaults = .standard) -> NSSize {
        guard let a = defaults.array(forKey: sizeKey(spec.id, kind, profile)) as? [Double], a.count == 2 else { return spec.cardSize }
        return clampCard(NSSize(width: a[0], height: a[1]), default: spec.cardSize)
    }

    static func saveCardSize(_ s: NSSize, id: String, _ kind: ThemeKind, _ profile: ProfileKind, defaults: UserDefaults = .standard) {
        defaults.set([Double(s.width), Double(s.height)], forKey: sizeKey(id, kind, profile))
    }

    /// Frame jendela baru saat sudut kanan bawah ditarik sejauh (dx, dy) (koordinat layar, y ke atas): sisi kiri
    /// dan atas tetap, ukuran kartu dibatasi `clampCard`.
    static func resized(_ start: NSRect, dx: CGFloat, dy: CGFloat, default d: NSSize, screen: NSRect?) -> NSRect {
        let pad = Theme.shadowPad
        let card = clampCard(NSSize(width: start.width - pad * 2 + dx, height: start.height - pad * 2 - dy), default: d, screen: screen)
        let w = card.width + pad * 2, h = card.height + pad * 2
        return NSRect(x: start.minX, y: start.maxY - h, width: w, height: h)
    }
}

/// Pegangan ubah ukuran di sudut kanan bawah kartu. Hanya aktif di jendela widget dan bila "Kunci posisi" mati.
final class ResizeGripView: NSView {
    static let size: CGFloat = 18
    /// Posisi mouse di layar; diganti di selftest.
    static var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// Tempat ukuran disimpan; diganti di selftest (tidak menulis UserDefaults asli).
    static var defaults: UserDefaults = .standard

    private var start: (mouse: NSPoint, frame: NSRect)?
    private var hover = false
    private var cursorPushed = false
    private var observer: NSObjectProtocol?

    private var widgetWindow: WidgetWindow? { window as? WidgetWindow }
    private var active: Bool { widgetWindow != nil && !WidgetLock.isOn }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { active ? super.hitTest(point) : nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, observer == nil {
            // "Kunci posisi" diubah dari menu → tampil / sembunyi.
            observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                              queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        } else if window == nil, let o = observer {
            NotificationCenter.default.removeObserver(o)
            observer = nil
            leave()
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    private static var cursor: NSCursor {
        if #available(macOS 15.0, *) { return .frameResize(position: .bottomRight, directions: .all) }
        return .crosshair
    }

    override func mouseEntered(with event: NSEvent) {
        guard active else { return }
        hover = true
        needsDisplay = true
        if !cursorPushed { Self.cursor.push(); cursorPushed = true }
    }

    override func mouseExited(with event: NSEvent) {
        guard start == nil else { return }
        leave()
    }

    private func leave() {
        hover = false
        needsDisplay = true
        if cursorPushed { NSCursor.pop(); cursorPushed = false }
    }

    override func mouseDown(with event: NSEvent) {
        guard let w = widgetWindow, active else { return }
        start = (Self.mouseLocation(), w.frame)
        w.motion?.setLifted(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let w = widgetWindow, let s = start, !WidgetLock.isOn else { return }
        let m = Self.mouseLocation()
        let d = Layouts.spec(w.widgetID, ThemeManager.shared.kind, ProfileState.shared.kind).cardSize
        let f = Layouts.resized(s.frame, dx: m.x - s.mouse.x, dy: m.y - s.mouse.y, default: d,
                                screen: (w.screen ?? NSScreen.main)?.visibleFrame)
        if f != w.frame { w.setFrame(f, display: true) }   // didMove → posisi disimpan (App.swift)
    }

    override func mouseUp(with event: NSEvent) {
        guard let w = widgetWindow, start != nil else { return }
        start = nil
        w.motion?.setLifted(false)
        let pad = Theme.shadowPad
        Layouts.saveCardSize(NSSize(width: w.frame.width - pad * 2, height: w.frame.height - pad * 2), id: w.widgetID,
                             ThemeManager.shared.kind, ProfileState.shared.kind, defaults: Self.defaults)
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { leave() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard active else { return }
        let comic = ThemeManager.shared.kind == .comic
        let anime = ThemeManager.shared.kind == .anime
        let color: NSColor = comic ? .black : (anime ? .white : NSColor(red: 0.36, green: 0.29, blue: 0.42, alpha: 1))
        color.withAlphaComponent(hover ? 0.75 : (comic ? 0.45 : 0.28)).setStroke()
        let path = NSBezierPath()
        path.lineWidth = comic ? 2 : 1.5
        path.lineCapStyle = .round
        let b = bounds.insetBy(dx: 4, dy: 4)
        for i in 0..<3 {
            let o = CGFloat(i) * 4.5
            path.move(to: NSPoint(x: b.maxX - o - 1, y: b.minY))
            path.line(to: NSPoint(x: b.maxX, y: b.minY + o + 1))
        }
        path.stroke()
    }
}

struct CardResizeGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeGripView { ResizeGripView() }
    func updateNSView(_ nsView: ResizeGripView, context: Context) {}
}

/// Isi jendela widget + pegangan ubah ukuran di sudut kanan bawah kartu (di dalam bayangan).
struct ResizableCard<Content: View>: View {
    let content: Content
    var body: some View {
        content.overlay(alignment: .bottomTrailing) {
            CardResizeGrip()
                .frame(width: ResizeGripView.size, height: ResizeGripView.size)
                .padding(Theme.shadowPad + 2)
        }
    }
}
