import AppKit

// MARK: - `--selftest editkeys`
//
// Shortcut edit di app tanpa menu Edit (EditKeys.swift): pemetaan tombol → aksi, lalu ⌘A/⌘C/⌘X/⌘V/⌘Z sintetis
// lewat performKeyEquivalent di WidgetWindow dan AuditDetailPanel offscreen dengan kotak teks (field editor seperti
// TextField SwiftUI). Isi clipboard dipulihkan setelahnya. Jendela tidak pernah ditampilkan.
extension SelfTest {
    @MainActor
    static func editKeys() -> Int32 {
        var fails = 0
        func expect(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "GAGAL ") + what); if !ok { fails += 1 } }

        let cmd: NSEvent.ModifierFlags = .command
        let map: [(NSEvent.ModifierFlags, String, String?)] = [
            (cmd, "x", "cut:"), (cmd, "c", "copy:"), (cmd, "v", "paste:"), (cmd, "a", "selectAll:"), (cmd, "z", "undo:"),
            ([.command, .shift], "Z", "redo:"), ([.command, .shift], "z", "redo:"), (cmd, "V", "paste:"),
            ([.command, .capsLock], "c", "copy:"), ([.command, .numericPad], "v", "paste:"),
            (cmd, "\r", nil), (cmd, "q", nil), ([.command, .option], "v", nil), ([.command, .shift], "v", nil),
            ([.control], "c", nil), ([], "v", nil),
        ]
        let bad = map.filter { f, k, want in EditKeys.action(flags: f, key: k).map(NSStringFromSelector) != want }
        expect(bad.isEmpty, "pemetaan ⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z; ⌘↩ / ⌘Q / ⌥⌘V / ⌃C tidak disentuh \(bad.map { "\($0.1)" })")

        // Clipboard pengguna disimpan dan dipulihkan.
        let pb = NSPasteboard.general
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
        defer {
            pb.clearContents()
            pb.writeObjects(saved.map { pairs in
                let it = NSPasteboardItem()
                for (t, d) in pairs { it.setData(d, forType: t) }
                return it
            })
        }

        func key(_ ch: String, _ flags: NSEvent.ModifierFlags = .command, _ w: NSWindow) -> Bool {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                           windowNumber: w.windowNumber, context: nil, characters: ch,
                                           charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0) else { return false }
            return w.performKeyEquivalent(with: e)
        }

        let windows: [(String, NSWindow)] = [("WidgetWindow", WidgetWindow(id: "selftest", size: NSSize(width: 300, height: 80))),
                                             ("AuditDetailPanel", AuditDetailPanel(size: NSSize(width: 300, height: 80), nonActivating: true))]
        for (name, w) in windows {
            let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 280, height: 24))
            field.isEditable = true
            let other = NSButton(frame: NSRect(x: 10, y: 40, width: 80, height: 24))
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
            root.addSubview(field); root.addSubview(other)
            w.contentView = root
            pb.clearContents(); pb.setString("ide dari clipboard", forType: .string)
            expect(w.makeFirstResponder(field), "\(name): kotak teks fokus")
            let pasted = key("v", .command, w)
            expect(pasted && field.stringValue == "ide dari clipboard", "\(name): ⌘V menempel (\(field.stringValue.debugDescription))")
            let all = key("a", .command, w)
            let ed = field.currentEditor()
            expect(all && ed?.selectedRange.length == field.stringValue.count, "\(name): ⌘A memilih semua")
            pb.clearContents()
            expect(key("c", .command, w) && pb.string(forType: .string) == "ide dari clipboard", "\(name): ⌘C menyalin")
            ed?.selectedRange = NSRange(location: 0, length: 4)
            expect(key("x", .command, w) && pb.string(forType: .string) == "ide " && field.currentEditor()?.string == "dari clipboard",
                   "\(name): ⌘X memotong")
            // Tanpa giliran run loop, tempel + potong jadi satu langkah undo: ⌘Z mengembalikan isi sebelum keduanya.
            let undone = key("z", .command, w)
            expect(undone && field.currentEditor()?.string != "dari clipboard",
                   "\(name): ⌘Z membatalkan (\(field.currentEditor()?.string.debugDescription ?? "-"))")
            // Fokus bukan di kotak teks: ⌘V tidak mengubah apa-apa (tombol diteruskan).
            field.currentEditor()?.string = "tetap"
            w.makeFirstResponder(other)
            pb.clearContents(); pb.setString("X", forType: .string)
            _ = key("v", .command, w)
            expect(field.stringValue == "tetap", "\(name): tanpa fokus teks, ⌘V tidak menempel (\(field.stringValue.debugDescription))")
            // ⌘↩ (kirim di widget Prompt) bukan shortcut edit.
            expect(!EditKeys.perform(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                      windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                      isARepeat: false, keyCode: 36)!, in: w), "\(name): ⌘↩ diteruskan")
            w.close()
        }
        print(fails == 0 ? "editkeys: semua lulus" : "editkeys: \(fails) GAGAL")
        return fails == 0 ? 0 : 1
    }
}
