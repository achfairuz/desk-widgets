import SwiftUI
import AppKit
import ImageIO

// MARK: - Moodboard (grid gambar dari satu folder)
//
// Folder dari config.json `moodboard.dir` (dipilih lewat tombol "Pilih folder…" atau
// `deskctl config set moodboard.dir ~/Pictures/moodboard`). Gambar langsung di folder itu (tanpa subfolder),
// terbaru dulu, paling banyak 60. Klik = buka gambar di app bawaan. Folder dicek ulang tiap 3 dtk.

struct MoodImage: Identifiable, Equatable {
    let url: URL
    let modified: Date
    var id: String { url.path }
}

@MainActor
final class MoodboardStore: ObservableObject {
    nonisolated static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp"]
    nonisolated static let limit = 60

    @Published private(set) var dir: URL?
    @Published private(set) var images: [MoodImage] = []
    @Published private(set) var thumbs: [String: NSImage] = [:]
    /// Folder di config tidak ada / tidak bisa dibaca.
    @Published private(set) var missing = false

    private var poller: Timer?
    private var loading: Set<String> = []
    private let queue = DispatchQueue(label: "deskwidgets.moodboard", qos: .utility)

    init(watch: Bool = true) {
        reload()
        guard watch else { return }
        poller = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func stop() { poller?.invalidate(); poller = nil }

    /// Gambar di `dir` (tanpa subfolder / file tersembunyi), terbaru dulu.
    nonisolated static func list(_ dir: URL) -> [MoodImage]? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return nil }
        let all = urls.filter { extensions.contains($0.pathExtension.lowercased()) }.map { u in
            MoodImage(url: u, modified: (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        return Array(all.sorted { ($0.modified, $0.url.path) > ($1.modified, $1.url.path) }.prefix(limit))
    }

    func reload() {
        let path = AppConfig.shared.value.moodboardDir
        let d = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if d != dir { dir = d; thumbs = [:] }
        guard let d else { images = []; missing = false; return }
        guard let list = Self.list(d) else {
            if !missing { missing = true }
            if !images.isEmpty { images = [] }
            return
        }
        if missing { missing = false }
        guard list != images else { return }
        // Thumbnail gambar yang berubah / hilang dibuang.
        let keep = Set(list.filter { n in images.contains(n) }.map(\.id))
        thumbs = thumbs.filter { keep.contains($0.key) }
        images = list
        for im in list where thumbs[im.id] == nil { loadThumb(im) }
    }

    private func loadThumb(_ im: MoodImage) {
        guard !loading.contains(im.id) else { return }
        loading.insert(im.id)
        queue.async {
            let t = Self.thumbnail(im.url, maxPixel: 360)
            Task { @MainActor in
                self.loading.remove(im.id)
                if let t, self.images.contains(im) { self.thumbs[im.id] = t }
            }
        }
    }

    nonisolated static func thumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Panel pilih folder; hasilnya disimpan ke config.json `moodboard.dir`.
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = dir ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        panel.prompt = "Pilih folder"
        panel.message = "Folder berisi gambar referensi untuk Moodboard"
        NSApp.activate()
        guard panel.runModal() == .OK, let u = panel.url else { return }
        AppConfig.shared.setMoodboardDir(u.path)
        reload()
    }

    func open(_ im: MoodImage) { NSWorkspace.shared.open(im.url) }

    func openFolder() { if let dir { NSWorkspace.shared.open(dir) } }
}

struct MoodboardWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: MoodboardStore

    var body: some View {
        KitCard(emoji: "🖼️", title: "Moodboard", captionColor: Comic.cyan, tilt: -0.5,
                trailing: store.images.isEmpty ? nil : "\(store.images.count) gambar") {
            VStack(alignment: .leading, spacing: 7) {
                if store.dir == nil {
                    KitEmpty(title: "Belum ada folder", hint: "Pilih folder berisi gambar referensi")
                } else if store.missing {
                    KitEmpty(title: "Folder tidak bisa dibaca", hint: store.dir.map { ($0.path as NSString).abbreviatingWithTildeInPath })
                } else if store.images.isEmpty {
                    KitEmpty(title: "Folder masih kosong", hint: "Taruh gambar (png, jpg, heic, webp, gif) di folder ini")
                } else {
                    ScrollView(.vertical) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 150), spacing: 6)], spacing: 6) {
                            ForEach(store.images) { im in cell(im) }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                HStack(spacing: 6) {
                    if let d = store.dir {
                        Button(action: { store.openFolder() }) {
                            Text("📁 " + d.lastPathComponent).font(p.body(10.5)).foregroundStyle(p.textSoft).lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Buka \((d.path as NSString).abbreviatingWithTildeInPath) di Finder")
                    }
                    Spacer(minLength: 0)
                    KitButton(title: store.dir == nil ? "Pilih folder…" : "Ganti folder…", primary: store.dir == nil,
                              help: "Pilih folder gambar untuk Moodboard") { store.chooseFolder() }
                }
            }
        }
    }

    private func cell(_ im: MoodImage) -> some View {
        Button(action: { store.open(im) }) {
            // Sel persegi; gambar mengisi sel (dipotong), bukan menentukan ukurannya.
            (p.isComic ? Color.white : p.soft)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let t = store.thumbs[im.id] {
                        Image(nsImage: t).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                    }
                }
            .clipShape(RoundedRectangle(cornerRadius: p.isComic ? 0 : 10, style: .continuous))
            .overlay {
                if p.isComic {
                    Rectangle().strokeBorder(Comic.ink, lineWidth: 2)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.cardStroke.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help(im.url.lastPathComponent)
    }
}
