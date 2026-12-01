import SwiftUI
import AppKit

@MainActor
final class HerdrStore: ObservableObject {
    @Published var clientRunning = false
    @Published var busy = false
    @Published var lastError: String?
    var timer: Timer?
    let queue = DispatchQueue(label: "deskwidgets.herdr")

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        queue.async {
            let running = HerdrStore.detectClient()
            Task { @MainActor in self.clientRunning = running }
        }
    }

    /// True kalau ada client herdr (bukan `herdr server` / subcommand) yang berjalan di sebuah terminal (tty).
    nonisolated static func detectClient() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "tty=,args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self)
        return isClientPresent(psOutput: out)
    }

    nonisolated static func isClientPresent(psOutput: String) -> Bool {
        for line in psOutput.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2, parts[0].hasPrefix("ttys") else { continue }
            let exe = (parts[1] as NSString).lastPathComponent
            guard exe == "herdr" else { continue }
            // Client = `herdr` tanpa subcommand (opsi diawali "-" masih dianggap client).
            if parts.count == 2 || parts[2].hasPrefix("-") { return true }
        }
        return false
    }

    nonisolated static let script = """
    tell application "Terminal"
        set foundTab to false
        repeat with w in windows
            repeat with t in tabs of w
                set procs to processes of t
                if procs contains "herdr" then
                    set selected tab of w to t
                    set index of w to 1
                    set foundTab to true
                    exit repeat
                end if
            end repeat
            if foundTab then exit repeat
        end repeat
        if not foundTab then do script "herdr"
        activate
        if foundTab then
            return "existing"
        else
            return "new"
        end if
    end tell
    """

    /// Buka herdr: pilih tab Terminal yang sudah menjalankan herdr, atau buka tab baru dengan `herdr`.
    func open() {
        guard !busy else { return }
        busy = true
        lastError = nil
        queue.async {
            var err: NSDictionary?
            let result = NSAppleScript(source: HerdrStore.script)?.executeAndReturnError(&err)
            let msg = err.map { "\($0[NSAppleScript.errorNumber] ?? "?"): \($0[NSAppleScript.errorMessage] ?? "")" }
            DebugLog.write("herdr open result=\(result?.stringValue ?? "nil") error=\(msg ?? "nil")")
            Task { @MainActor in
                self.busy = false
                if let msg { self.lastError = msg }
                self.refresh()
            }
        }
    }
}

/// Lapisan klik + drag: klik tanpa menggeser = aksi; menggeser = memindah jendela.
struct ClickOrDragArea: NSViewRepresentable {
    var onClick: () -> Void
    var onHover: (Bool) -> Void

    final class V: NSView {
        var onClick: () -> Void = {}
        var onHover: (Bool) -> Void = { _ in }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { onHover(true); NSCursor.pointingHand.push() }
        override func mouseExited(with event: NSEvent) { onHover(false); NSCursor.pop() }
        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            let before = w.frame.origin
            w.performDrag(with: event) // kembali setelah mouse dilepas
            let after = w.frame.origin
            if abs(before.x - after.x) < 2 && abs(before.y - after.y) < 2 { onClick() }
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.onClick = onClick; v.onHover = onHover; return v }
    func updateNSView(_ v: V, context: Context) { v.onClick = onClick; v.onHover = onHover }
}

struct HerdrWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: HerdrStore
    @State var hover = false

    var status: String {
        if store.busy { return "membuka…" }
        if store.lastError != nil { return "perlu izin Automation ⚠︎" }
        return store.clientRunning ? "sedang jalan ✦" : "buka herdr"
    }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var classicBody: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: p.herdrIconGradient,
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(">_")
                    .font(.system(size: 17, weight: .heavy, design: .monospaced))
                    .foregroundStyle(Color.white)
                Text(p.decoEmoji).font(.system(size: 14)).offset(x: 15, y: -15)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 2) {
                Text("herdr")
                    .font(Theme.font(16, .bold))
                    .foregroundStyle(p.ink)
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.clientRunning ? Color(hex: 0x7BD389) : p.accentSoft)
                        .frame(width: 7, height: 7)
                    Text(status)
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(p.inkSoft)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(p.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hover ? p.accentSoft : p.soft))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardBackground(hover: hover))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(hover ? p.accentSoft : p.cardStroke, lineWidth: 1.5)
        )
        .shadow(color: p.shadow.opacity(hover ? 1.4 : 1), radius: hover ? 11 : 9, x: 0, y: 4)
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .overlay(ClickOrDragArea(onClick: { store.open() }, onHover: { hover = $0 }))
        .help("Klik untuk membuka herdr di Terminal")
        .padding(Theme.shadowPad)
    }
}
