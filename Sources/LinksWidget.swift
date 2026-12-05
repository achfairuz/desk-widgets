import SwiftUI
import AppKit

// MARK: - Tautan Cepat (links.json)
//
// AppPaths.support/links.json: {"links": [{"id": "1", "title": "Meta Ads", "url": "https://…"}]}
// `url` boleh alamat web (tanpa skema → https://), skema lain (mailto:, figma://), atau path file/app
// ("/Applications/Figma.app", "~/Dokumen/brief.pdf"). Diisi dari widget atau `deskctl links …`.

struct QuickLink: Identifiable, Equatable {
    var id: String
    var title: String
    var url: String

    enum Kind { case web, file, other }

    var kind: Kind {
        if url.hasPrefix("/") || url.hasPrefix("~") { return .file }
        if let s = URL(string: url)?.scheme?.lowercased(), !s.isEmpty { return s == "http" || s == "https" ? .web : .other }
        return .web
    }

    /// URL yang dibuka: path → file URL; tanpa skema → https://.
    var target: URL? {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty else { return nil }
        if u.hasPrefix("/") || u.hasPrefix("~") { return URL(fileURLWithPath: (u as NSString).expandingTildeInPath) }
        if let parsed = URL(string: u), let s = parsed.scheme, !s.isEmpty, !Self.looksLikeHostPort(u) { return parsed }
        return URL(string: "https://" + u)
    }

    /// "localhost:3000" terbaca sebagai skema "localhost"; anggap alamat web.
    private static func looksLikeHostPort(_ u: String) -> Bool {
        guard !u.contains("://"), let i = u.firstIndex(of: ":") else { return false }
        let rest = u[u.index(after: i)...]
        return rest.first?.isNumber == true
    }

    /// Teks kecil di bawah judul: host untuk web, nama file untuk path.
    var subtitle: String {
        switch kind {
        case .file: return (url as NSString).abbreviatingWithTildeInPath
        default: return target?.host ?? url
        }
    }

    static func parse(_ obj: [String: Any]) -> [QuickLink] {
        ((obj["links"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, d in
            guard let u = DataFile.str(d["url"])?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty else { return nil }
            let t = DataFile.str(d["title"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return QuickLink(id: DataFile.str(d["id"]) ?? "\(i + 1)", title: t.isEmpty ? u : t, url: u)
        }
    }
}

@MainActor
final class LinksStore: JSONWatchStore {
    static let fileURL = DataFile.url("links.json")
    @Published var links: [QuickLink] = []

    init(watch: Bool = true) { super.init(url: Self.fileURL, watch: watch) }

    override func parse(_ obj: [String: Any]) {
        let l = QuickLink.parse(obj)
        if l != links { links = l }
    }

    func add(title: String, url: String) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty else { return }
        mutate { obj in
            var list = obj["links"] as? [[String: Any]] ?? []
            list.append(["id": DataFile.nextID(list), "title": title.trimmingCharacters(in: .whitespacesAndNewlines), "url": u])
            obj["links"] = list
        }
    }

    func remove(_ id: String) {
        mutate { obj in
            var list = obj["links"] as? [[String: Any]] ?? []
            // Entri tanpa id memakai nomor urut (lihat parse).
            list = list.enumerated().filter { (DataFile.str($0.element["id"]) ?? "\($0.offset + 1)") != id }.map(\.element)
            obj["links"] = list
        }
    }

    func open(_ l: QuickLink) {
        guard let u = l.target else { return }
        let ok = NSWorkspace.shared.open(u)
        DebugLog.write("link open \(u.absoluteString) ok=\(ok)")
    }
}

struct LinksWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: LinksStore
    @State private var adding = false
    @State private var newTitle = ""
    @State private var newURL = ""

    var body: some View {
        KitCard(emoji: "🔗", title: "Tautan Cepat", captionColor: Comic.cyan, tilt: 0.5) {
            VStack(alignment: .leading, spacing: 7) {
                if adding { addForm }
                if store.links.isEmpty && !adding {
                    KitEmpty(title: "Belum ada tautan", hint: "Tambah situs, dokumen, atau app\nyang sering dibuka")
                } else {
                    ScrollView(.vertical) {
                        VStack(spacing: p.isComic ? 5 : 4) {
                            ForEach(store.links) { l in row(l) }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                HStack(spacing: 6) {
                    if let e = store.error {
                        Text("⚠︎ \(e)").font(p.body(10)).foregroundStyle(p.accent).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if !adding {
                        KitButton(title: "+ Tautan", primary: true, help: "Tambah tautan baru") { adding = true }
                    }
                }
            }
        }
    }

    private func icon(_ l: QuickLink) -> some View {
        Group {
            if l.kind == .file, let u = l.target, FileManager.default.fileExists(atPath: u.path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().interpolation(.high)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: l.kind == .web ? "globe" : (l.kind == .file ? "doc" : "arrow.up.forward.app"))
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(p.isComic ? Comic.ink : p.accent)
                    .frame(width: 20, height: 20)
            }
        }
    }

    private func row(_ l: QuickLink) -> some View {
        HStack(spacing: 7) {
            Button(action: { store.open(l) }) {
                HStack(spacing: 7) {
                    icon(l)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(l.title).font(p.body(12, bold: true)).foregroundStyle(p.text).lineLimit(1)
                        Text(l.subtitle).font(p.body(9.5)).foregroundStyle(p.textSoft).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.textSoft)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Buka \(l.url)")
            KitIconButton(system: "xmark", help: "Hapus tautan ini", size: 16) { store.remove(l.id) }
                .opacity(0.6)
        }
        .kitRow()
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 5) {
            KitField(placeholder: "Judul (opsional)", text: $newTitle, onSubmit: save)
            HStack(spacing: 5) {
                KitField(placeholder: "https://… atau path file/app", text: $newURL, onSubmit: save)
                KitIconButton(system: "folder", help: "Pilih file atau app…", size: 22, action: pick)
            }
            HStack(spacing: 6) {
                KitButton(title: "Simpan", primary: true, action: save)
                KitButton(title: "Batal") { adding = false; newTitle = ""; newURL = "" }
                Spacer(minLength: 0)
            }
        }
        .padding(.bottom, 2)
    }

    private func save() {
        guard !newURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.add(title: newTitle, url: newURL)
        newTitle = ""; newURL = ""; adding = false
    }

    /// Pilih file / app lewat panel sistem; judul diisi dari nama file kalau masih kosong.
    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Pilih"
        NSApp.activate()
        guard panel.runModal() == .OK, let u = panel.url else { return }
        newURL = u.path
        if newTitle.trimmingCharacters(in: .whitespaces).isEmpty { newTitle = u.deletingPathExtension().lastPathComponent }
    }
}
