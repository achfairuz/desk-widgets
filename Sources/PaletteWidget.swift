import SwiftUI
import AppKit

// MARK: - Palet Warna (palette.json)
//
// AppPaths.support/palette.json: {"palettes": [{"id": "1", "name": "Brand", "colors": ["#FF8FB8", "#5B4A6B"]}]}
// Klik swatch = salin hex; klik kanan = hapus. Warna baru dari hex yang diketik atau color picker sistem.
// Bisa juga diisi lewat `deskctl palette …`.

struct ColorPalette: Identifiable, Equatable {
    var id: String
    var name: String
    var colors: [String]      // "#RRGGBB"

    static func parse(_ obj: [String: Any]) -> [ColorPalette] {
        ((obj["palettes"] as? [[String: Any]]) ?? []).enumerated().map { i, d in
            let id = DataFile.str(d["id"]) ?? "\(i + 1)"
            let name = DataFile.str(d["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let colors = ((d["colors"] as? [Any]) ?? []).compactMap { HexColor.normalize(DataFile.str($0) ?? "") }
            return ColorPalette(id: id, name: name.isEmpty ? "Palet \(id)" : name, colors: colors)
        }
    }
}

enum HexColor {
    /// "#abc", "aabbcc", "#AABBCC" → "#AABBCC"; selain itu nil.
    static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        return s.count == 6 ? "#" + s : nil
    }

    static func value(_ hex: String) -> UInt32? {
        normalize(hex).flatMap { UInt32($0.dropFirst(), radix: 16) }
    }

    static func color(_ hex: String) -> Color { Color(hex: value(hex) ?? 0x888888) }

    static func hex(_ c: Color) -> String {
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return "#888888" }
        let r = Int((n.redComponent * 255).rounded()), g = Int((n.greenComponent * 255).rounded()), b = Int((n.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
    }

    /// Teks di atas warna ini sebaiknya gelap?
    static func isLight(_ hex: String) -> Bool {
        guard let v = value(hex) else { return true }
        let r = Double((v >> 16) & 0xFF), g = Double((v >> 8) & 0xFF), b = Double(v & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 150
    }
}

@MainActor
final class PaletteStore: JSONWatchStore {
    static let fileURL = DataFile.url("palette.json")
    @Published var palettes: [ColorPalette] = []

    init(watch: Bool = true) { super.init(url: Self.fileURL, watch: watch) }

    override func parse(_ obj: [String: Any]) {
        let l = ColorPalette.parse(obj)
        if l != palettes { palettes = l }
    }

    private func edit(_ id: String, _ change: (inout [String: Any]) -> Void) {
        mutate { obj in
            var list = obj["palettes"] as? [[String: Any]] ?? []
            guard let i = list.indices.first(where: { (DataFile.str(list[$0]["id"]) ?? "\($0 + 1)") == id }) else { return }
            if list[i]["id"] == nil { list[i]["id"] = id }
            change(&list[i])
            obj["palettes"] = list
        }
    }

    /// Palet baru; mengembalikan id-nya.
    @discardableResult
    func addPalette(name: String? = nil) -> String {
        var newID = ""
        mutate { obj in
            var list = obj["palettes"] as? [[String: Any]] ?? []
            newID = DataFile.nextID(list)
            let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            list.append(["id": newID, "name": n.isEmpty ? "Palet \(newID)" : n, "colors": [String]()])
            obj["palettes"] = list
        }
        return newID
    }

    func removePalette(_ id: String) {
        mutate { obj in
            let list = obj["palettes"] as? [[String: Any]] ?? []
            obj["palettes"] = list.enumerated().filter { (DataFile.str($0.element["id"]) ?? "\($0.offset + 1)") != id }.map(\.element)
        }
    }

    func rename(_ id: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        edit(id) { $0["name"] = n }
    }

    /// Tambah warna (hex apa pun yang valid; duplikat di palet yang sama diabaikan). false = hex tidak valid.
    @discardableResult
    func addColor(_ hex: String, to id: String) -> Bool {
        guard let h = HexColor.normalize(hex) else { return false }
        edit(id) { d in
            var cs = ((d["colors"] as? [Any]) ?? []).compactMap { DataFile.str($0) }
            if !cs.contains(where: { HexColor.normalize($0) == h }) { cs.append(h) }
            d["colors"] = cs
        }
        return true
    }

    func removeColor(_ hex: String, from id: String) {
        let h = HexColor.normalize(hex)
        edit(id) { d in
            d["colors"] = ((d["colors"] as? [Any]) ?? []).compactMap { DataFile.str($0) }.filter { HexColor.normalize($0) != h }
        }
    }

    func copy(_ hex: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
    }
}

struct PaletteWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: PaletteStore
    /// Palet tujuan warna baru (default: palet pertama).
    @State private var activeID: String?
    @State private var hexText = ""
    @State private var picked = Color(hex: 0xFF8FB8)
    @State private var copied: String?
    @State private var invalid = false
    @State private var renaming: String?
    @State private var renameText = ""

    private var active: ColorPalette? { store.palettes.first { $0.id == activeID } ?? store.palettes.first }

    var body: some View {
        KitCard(emoji: "🎨", title: "Palet Warna", captionColor: Comic.yellow, tilt: 0.4,
                trailing: copied.map { "Tersalin \($0)" }) {
            VStack(alignment: .leading, spacing: 7) {
                if store.palettes.isEmpty {
                    KitEmpty(title: "Belum ada palet", hint: "Buat palet, lalu tambah warna\ndari hex atau color picker")
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(store.palettes) { pal in section(pal) }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                addBar
            }
        }
    }

    private func section(_ pal: ColorPalette) -> some View {
        let isActive = pal.id == active?.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if renaming == pal.id {
                    KitField(placeholder: "Nama palet", text: $renameText) {
                        store.rename(pal.id, renameText); renaming = nil
                    }
                    .frame(maxWidth: 170)
                } else {
                    Button(action: { activeID = pal.id }) {
                        HStack(spacing: 4) {
                            Text(isActive ? "●" : "○").font(.system(size: 8)).foregroundStyle(isActive ? p.accent : p.textSoft)
                            Text(p.isComic ? pal.name.uppercased() : pal.name).font(p.label(11.5)).foregroundStyle(p.text).lineLimit(1)
                            Text("\(pal.colors.count)").font(p.body(9.5)).foregroundStyle(p.textSoft)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help(isActive ? "Warna baru masuk ke palet ini" : "Jadikan palet tujuan warna baru")
                    .contextMenu {
                        Button("Ganti nama") { renameText = pal.name; renaming = pal.id }
                        Button("Hapus palet") { store.removePalette(pal.id) }
                    }
                }
                Spacer(minLength: 0)
                KitIconButton(system: "pencil", help: "Ganti nama palet", size: 16) { renameText = pal.name; renaming = pal.id }
                    .opacity(0.6)
                KitIconButton(system: "xmark", help: "Hapus palet ini", size: 16) { store.removePalette(pal.id) }
                    .opacity(0.6)
            }
            if pal.colors.isEmpty {
                Text("Belum ada warna").font(p.body(10.5)).foregroundStyle(p.textSoft)
            } else {
                FlowRow(spacing: 5) {
                    ForEach(pal.colors, id: \.self) { hex in swatch(hex, pal) }
                }
            }
        }
    }

    private func swatch(_ hex: String, _ pal: ColorPalette) -> some View {
        let light = HexColor.isLight(hex)
        return Button(action: { copyHex(hex) }) {
            Text(copied == hex ? "✓" : hex.dropFirst())
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(light ? Color.black.opacity(0.7) : Color.white.opacity(0.92))
                .frame(width: 52, height: 34, alignment: .bottom)
                .padding(.bottom, 3)
                .background {
                    if p.isComic {
                        Rectangle().fill(HexColor.color(hex)).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                            .background(Rectangle().fill(Comic.ink).offset(x: 2, y: 2))
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(HexColor.color(hex))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(p.isAnime ? Color.white.opacity(0.25) : Color.black.opacity(0.08), lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("\(hex) · klik = salin, klik kanan = hapus")
        .contextMenu {
            Button("Salin \(hex)") { copyHex(hex) }
            Button("Hapus dari \(pal.name)") { store.removeColor(hex, from: pal.id) }
        }
    }

    private var addBar: some View {
        let picker = ColorPicker("", selection: $picked, supportsOpacity: false)
            .labelsHidden()
            .frame(width: 40, height: 22)
            .help("Pilih warna dengan color picker sistem")
            .onChange(of: picked) { _, c in hexText = HexColor.hex(c); invalid = false }
        let field = KitField(placeholder: "#RRGGBB", text: $hexText, mono: true, onSubmit: addColor)
            .frame(width: 88)
            .overlay(alignment: .trailing) {
                if invalid { Text("?").font(p.label(11)).foregroundStyle(p.isComic ? Comic.red : p.accent).padding(.trailing, 6) }
            }
        let addC = KitButton(title: "+ Warna", primary: true,
                             help: active.map { "Tambah ke palet \($0.name)" } ?? "Tambah warna (palet dibuat otomatis)", action: addColor)
        let addP = KitButton(title: "+ Palet", help: "Buat palet baru") { activeID = store.addPalette() }
        // Kartu sempit: tombol pindah ke baris kedua (bukan dipecah).
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { picker; field; addC; Spacer(minLength: 0); addP }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) { picker; field; Spacer(minLength: 0) }
                HStack(spacing: 5) { addC; Spacer(minLength: 0); addP }
            }
        }
    }

    private func addColor() {
        let raw = hexText.trimmingCharacters(in: .whitespaces).isEmpty ? HexColor.hex(picked) : hexText
        guard let hex = HexColor.normalize(raw) else { invalid = true; return }
        invalid = false
        let target = active?.id ?? store.addPalette()
        activeID = target
        store.addColor(hex, to: target)
        hexText = ""
    }

    private func copyHex(_ hex: String) {
        store.copy(hex)
        copied = hex
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if copied == hex { copied = nil } }
    }
}
