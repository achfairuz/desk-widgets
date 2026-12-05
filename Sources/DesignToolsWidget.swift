import AppKit
import SwiftUI

// MARK: - Widget "Alat Desain" (profil Desain)
//
// Tombol buka Figma, FigCraft, Photoshop (+ Illustrator / Sketch bila terpasang), file terbaru tiap alat lewat
// Spotlight (*.figcraft, *.psd, *.ai, *.sketch; klik = buka di app-nya), tautan file Figma yang disimpan pengguna
// (design-tools.json, juga `deskctl tools figma …`), dan pengambil warna layar (NSColorSampler) yang langsung
// menambah warna ke Palet ("Dari layar" di palette.json). App yang tidak terpasang: Figma → "Buka di web",
// lainnya → "Belum terpasang" (redup), bukan error.

struct FigmaLink: Identifiable, Equatable {
    let id: String
    let title: String
    let url: String
    var target: URL? { FigmaLink.normalize(url) }

    /// URL Figma yang valid (https ditambahkan bila tanpa skema; host figma.com / *.figma.com), selain itu nil.
    static func normalize(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let u = URL(string: t), ["https", "http"].contains(u.scheme?.lowercased() ?? ""),
              let h = u.host?.lowercased(), h == "figma.com" || h.hasSuffix(".figma.com") else { return nil }
        return u
    }

    /// Judul dari URL: bagian path terakhir ("Landing-Page" → "Landing Page"), atau host.
    static func title(from u: URL) -> String {
        let last = u.pathComponents.filter { $0 != "/" }.last ?? ""
        let t = (last.removingPercentEncoding ?? last).replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? (u.host ?? u.absoluteString) : t
    }

    static func parse(_ obj: [String: Any]) -> [FigmaLink] {
        ((obj["figma"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, d in
            guard let url = DataFile.str(d["url"]), !url.isEmpty else { return nil }
            let title = DataFile.str(d["title"]).flatMap { $0.isEmpty ? nil : $0 } ?? normalize(url).map(title(from:)) ?? url
            return FigmaLink(id: DataFile.str(d["id"]) ?? "\(i + 1)", title: title, url: url)
        }
    }
}

@MainActor
final class DesignToolsStore: JSONWatchStore {
    static let fileURL = DataFile.url("design-tools.json")
    /// Ekstensi file terbaru per alat.
    static let extensions: [(tool: String, ext: String)] = [("figcraft", "figcraft"), ("photoshop", "psd"),
                                                            ("illustrator", "ai"), ("sketch", "sketch")]

    @Published var figma: [FigmaLink] = []
    @Published var tools: [ToolEntry] = []
    @Published var recent: [String: [RecentFile]] = [:]
    @Published var addError: String?
    /// Warna terakhir dari pengambil warna layar.
    @Published var picked: String?
    private var refresher: Timer?
    private let live: Bool

    /// `live: false` = render uji: tanpa timer, file terbaru dimuat sekali secara sinkron (`loadRecentNow`).
    init(watch: Bool = true, live: Bool = true) {
        self.live = live
        super.init(url: Self.fileURL, watch: watch)
        refreshTools()
        guard live else { return }
        refreshRecent()
        // App terpasang / file baru: cukup tiap 10 menit (mdfind murah, tapi tidak perlu sering).
        refresher = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTools(); self?.refreshRecent() }
        }
    }

    override func stop() { super.stop(); refresher?.invalidate(); refresher = nil }

    override func parse(_ obj: [String: Any]) {
        let l = FigmaLink.parse(obj)
        if l != figma { figma = l }
    }

    func refreshTools() {
        let t = ToolEntry.resolve(ToolCatalog.design)
        if t != tools { tools = t }
    }

    /// Alat yang file-nya dicari: FigCraft dan Photoshop selalu, Illustrator / Sketch bila terpasang.
    private var searched: [(tool: String, ext: String)] {
        Self.extensions.filter { e in e.tool == "figcraft" || e.tool == "photoshop" || tools.contains { $0.id == e.tool } }
    }

    func refreshRecent() {
        let list = searched
        Task { [weak self] in
            var out: [String: [RecentFile]] = [:]
            for e in list { out[e.tool] = await RecentFiles.find(ext: e.ext, limit: 4) }
            guard let self else { return }
            if out != self.recent { self.recent = out }
        }
    }

    /// Render uji: cari file terbaru sekarang (menunggu mdfind, maksimal beberapa detik).
    func loadRecentNow() {
        var out: [String: [RecentFile]] = [:]
        for e in searched { out[e.tool] = RecentFiles.findSync(ext: e.ext, limit: 4) }
        recent = out
    }

    func entry(_ id: String) -> ToolEntry? { tools.first { $0.id == id } }

    /// Tambah tautan Figma; false = bukan tautan Figma.
    @discardableResult
    func addFigma(_ raw: String, title: String = "") -> Bool {
        guard let u = FigmaLink.normalize(raw) else {
            addError = "Bukan tautan Figma (figma.com/…)"
            return false
        }
        addError = nil
        mutate { obj in
            var list = obj["figma"] as? [[String: Any]] ?? []
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            list.append(["id": DataFile.nextID(list), "title": t.isEmpty ? FigmaLink.title(from: u) : t, "url": u.absoluteString])
            obj["figma"] = list
        }
        return true
    }

    func removeFigma(_ id: String) {
        mutate { obj in
            let list = obj["figma"] as? [[String: Any]] ?? []
            obj["figma"] = list.enumerated().filter { (DataFile.str($0.element["id"]) ?? "\($0.offset + 1)") != id }.map(\.element)
        }
    }

    /// Buka tautan Figma: di app Figma bila terpasang, selain itu di browser.
    func open(_ l: FigmaLink) {
        guard let u = l.target else { return }
        if let e = entry("figma"), case .installed = e.status { e.open(files: [u]) } else { NSWorkspace.shared.open(u) }
    }

    func open(_ f: RecentFile, tool: String) {
        if let e = entry(tool) { e.open(files: [f.url]) } else { NSWorkspace.shared.open(f.url) }
    }

    /// Nama palet tujuan pengambil warna.
    static let pickedPalette = "Dari layar"

    /// Ambil warna dari layar (kaca pembesar sistem) → palet "Dari layar" (dibuat bila belum ada).
    func pickColor(into palettes: PaletteStore) {
        NSColorSampler().show { [weak self, weak palettes] c in
            MainActor.assumeIsolated {
                guard let c, let hex = HexColor.from(c), let palettes else { return }
                let id = palettes.palettes.first { $0.name == Self.pickedPalette }?.id ?? palettes.addPalette(name: Self.pickedPalette)
                palettes.addColor(hex, to: id)
                self?.picked = hex
                DebugLog.write("warna diambil \(hex)")
            }
        }
    }
}

extension HexColor {
    /// NSColor → "#RRGGBB" (sRGB).
    static func from(_ c: NSColor) -> String? {
        guard let s = c.usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(s.redComponent), b(s.greenComponent), b(s.blueComponent))
    }
}

struct DesignToolsWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: DesignToolsStore
    @ObservedObject var palettes: PaletteStore
    @State private var newFigma = ""
    @State private var addingFigma = false

    private var pickerTile: some View {
        Button(action: { store.pickColor(into: palettes) }) {
            HStack(spacing: 6) {
                Group {
                    if let h = store.picked {
                        RoundedRectangle(cornerRadius: p.isComic ? 0 : 6, style: .continuous).fill(HexColor.color(h))
                            .overlay(RoundedRectangle(cornerRadius: p.isComic ? 0 : 6, style: .continuous)
                                .strokeBorder(p.isComic ? Comic.ink : p.line, lineWidth: 1))
                    } else {
                        Image(systemName: "eyedropper.halffull").font(.system(size: 12, weight: .bold))
                            .foregroundStyle(p.isComic ? Comic.ink : p.accent)
                    }
                }
                .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Ambil warna").font(p.body(11.5, bold: true)).foregroundStyle(p.text)
                    Text(store.picked.map { "\($0) → Palet" } ?? "dari layar → Palet").font(p.body(9)).foregroundStyle(p.textSoft)
                }
                .lineLimit(1).fixedSize()
            }
            .padding(.leading, 5).padding(.trailing, 9).padding(.vertical, 4)
            .background {
                if p.isComic {
                    Rectangle().fill(Comic.yellow).overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.8))
                        .background(Rectangle().fill(Comic.ink).offset(x: 2, y: 2))
                } else {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.accent.opacity(p.isAnime ? 0.32 : 0.2))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("Pilih warna di mana saja di layar; warnanya masuk ke palet \"\(DesignToolsStore.pickedPalette)\"")
    }

    var body: some View {
        KitCard(emoji: "🛠️", title: "Alat Desain", captionColor: Comic.cyan, tilt: -0.4) {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(store.tools) { t in ToolTile(entry: t) { t.open() } }
                    pickerTile
                }
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(DesignToolsStore.extensions, id: \.tool) { e in
                            if let files = store.recent[e.tool], !files.isEmpty {
                                ToolSection(title: "\(store.entry(e.tool)?.app.name ?? e.tool) · file terbaru")
                                ForEach(files) { f in
                                    ToolFileRow(icon: NSWorkspace.shared.icon(forFile: f.url.path), title: f.name,
                                                detail: RecentFiles.ago(f.modified), help: f.url.path) { store.open(f, tool: e.tool) }
                                }
                            }
                        }
                        figmaSection
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private var figmaSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            ToolSection(title: "Figma · file tersimpan") {
                if !addingFigma {
                    KitButton(title: "+ Tautan", help: "Simpan tautan file Figma") { addingFigma = true }
                }
            }
            if addingFigma {
                HStack(spacing: 5) {
                    KitField(placeholder: "Tempel tautan figma.com/…", text: $newFigma, onSubmit: saveFigma)
                    KitButton(title: "Simpan", primary: true, action: saveFigma)
                    KitIconButton(system: "xmark", help: "Batal", size: 18) { addingFigma = false; newFigma = ""; store.addError = nil }
                }
                if let e = store.addError {
                    Text(e).font(p.body(10)).foregroundStyle(p.isComic ? Comic.red : p.accent)
                }
            }
            if store.figma.isEmpty && !addingFigma {
                Text(figmaHint).font(p.body(10)).foregroundStyle(p.textSoft).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(store.figma) { l in
                ToolFileRow(icon: nil, symbol: "f.square", title: l.title,
                            detail: store.entry("figma").map { if case .installed = $0.status { return "app" } else { return "web" } } ?? "web",
                            help: l.url, action: { store.open(l) }, onRemove: { store.removeFigma(l.id) })
            }
        }
    }

    private var figmaHint: String {
        if let e = store.entry("figma"), case .installed = e.status { return "Simpan tautan file Figma untuk dibuka cepat." }
        return "Figma belum terpasang: tautan dibuka di browser."
    }

    private func saveFigma() {
        if store.addFigma(newFigma) { newFigma = ""; addingFigma = false }
    }
}
