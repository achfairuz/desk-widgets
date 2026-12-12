import AppKit

// MARK: - ⌘X ⌘C ⌘V ⌘A ⌘Z ⇧⌘Z untuk semua kotak teks
//
// DeskWidgets adalah app accessory tanpa menu utama, jadi shortcut edit tidak pernah sampai ke kotak teks (NSText /
// field editor TextField SwiftUI): biasanya menu Edit yang mengubahnya menjadi aksi cut:/copy:/paste:. Jendela widget
// (WidgetWindow), panel (AuditDetailPanel: detail tugas, popup PM, balasan) dan jendela Tambah MCP memanggil
// `EditKeys.perform` setelah `super.performKeyEquivalent` tidak menanganinya: view yang menangani sendiri (editor
// widget Prompt: ⌘V gambar → lampiran, ⌘↩ kirim) tetap didahulukan. Aksi dikirim ke responder chain, jadi hanya
// berlaku kalau yang fokus memang bisa mengedit; selain itu tombol diteruskan seperti biasa. Klik kanan di kotak teks
// memakai menu bawaan field editor (Cut/Copy/Paste), yang juga lewat responder chain.
enum EditKeys {
    /// Aksi untuk satu tombol + modifier (bagian murni, diuji `--selftest editkeys`); nil = bukan shortcut edit.
    static func action(flags: NSEvent.ModifierFlags, key: String) -> Selector? {
        let f = flags.intersection([.command, .shift, .option, .control])
        let k = key.lowercased()
        if f == .command {
            switch k {
            case "x": return #selector(NSText.cut(_:))
            case "c": return #selector(NSText.copy(_:))
            case "v": return #selector(NSText.paste(_:))
            case "a": return #selector(NSText.selectAll(_:))
            case "z": return Selector(("undo:"))
            default: return nil
            }
        }
        if f == [.command, .shift], k == "z" { return Selector(("redo:")) }
        return nil
    }

    /// true = aksi edit ditangani responder chain jendela `window` (mulai dari first responder-nya, jadi juga berlaku
    /// untuk panel non-aktivasi yang bukan key window aplikasi).
    @discardableResult
    static func perform(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown,
              let sel = action(flags: event.modifierFlags, key: event.charactersIgnoringModifiers ?? "") else { return false }
        if let r = window.firstResponder, r.tryToPerform(sel, with: window) { return true }
        return NSApp.sendAction(sel, to: nil, from: window)
    }
}
