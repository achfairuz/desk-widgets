import AppKit
import SwiftUI

// MARK: - Alat per profil (bagian bersama)
//
// Setiap profil punya widget alat sendiri (default nyala, lihat WidgetID.profileTools):
// - developer : Alat Dev (DevToolsWidget.swift)
// - design    : Alat Desain (DesignToolsWidget.swift)
// - marketing : Kanal Marketing (ChannelsWidget.swift)
// Di sini: katalog app (dicari lewat bundle id lalu nama di /Applications, ~/Applications), status terpasang /
// buka di web / belum terpasang, file terbaru lewat Spotlight (mdfind, dibatasi folder rumah + batas waktu; tidak
// pernah memindai disk), dan petak alat yang mengikuti tema.

/// Satu alat yang bisa dibuka: app lokal, dengan cadangan web.
struct ToolApp: Identifiable, Equatable {
    let id: String
    let name: String
    /// Bundle id kandidat (urutan = prioritas).
    var bundleIDs: [String] = []
    /// Awalan nama .app di folder Applications ("Adobe Photoshop" cocok dengan "Adobe Photoshop 2025.app", juga di
    /// dalam subfolder satu tingkat seperti "Adobe Photoshop 2025/").
    var namePrefixes: [String] = []
    /// Ikon SF Symbols saat app tidak terpasang / tidak punya app.
    var symbol: String = "app"
    /// Dibuka di browser bila app tidak terpasang (nil = "Belum terpasang").
    var web: URL? = nil
    /// Hanya tampil bila terpasang (mis. Illustrator, Sketch).
    var onlyIfInstalled = false
    /// Warna aksen petak.
    var tint: UInt32 = 0xB79CFF

    enum Status: Equatable {
        case installed(URL)
        case web(URL)
        case missing
    }

    /// Folder tempat app dicari (bisa diganti untuk uji).
    static var appDirs: [URL] = [URL(fileURLWithPath: "/Applications"),
                                 URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications"),
                                 URL(fileURLWithPath: "/System/Applications"),
                                 URL(fileURLWithPath: "/System/Applications/Utilities")]
    /// Pencarian bundle id (bisa diganti untuk uji).
    static var bundleLookup: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }

    func locate() -> URL? {
        for b in bundleIDs { if let u = Self.bundleLookup(b) { return u } }
        guard !namePrefixes.isEmpty else { return nil }
        let fm = FileManager.default
        func match(_ n: String) -> Bool { n.hasSuffix(".app") && namePrefixes.contains { n.lowercased().hasPrefix($0.lowercased()) } }
        for dir in Self.appDirs {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            if let n = names.sorted().last(where: match) { return dir.appendingPathComponent(n) }
            // Satu tingkat lebih dalam: "Adobe Photoshop 2025/Adobe Photoshop 2025.app".
            for sub in names where !sub.hasSuffix(".app") && namePrefixes.contains(where: { sub.lowercased().hasPrefix($0.lowercased()) }) {
                let d = dir.appendingPathComponent(sub)
                if let n = (try? fm.contentsOfDirectory(atPath: d.path))?.sorted().last(where: match) { return d.appendingPathComponent(n) }
            }
        }
        return nil
    }

    func status() -> Status {
        if let u = locate() { return .installed(u) }
        if let w = web { return .web(w) }
        return .missing
    }
}

/// Katalog alat per profil.
enum ToolCatalog {
    static let figma = ToolApp(id: "figma", name: "Figma", bundleIDs: ["com.figma.Desktop"], namePrefixes: ["Figma"],
                               symbol: "f.square", web: URL(string: "https://www.figma.com/files"), tint: 0xA259FF)
    static let figcraft = ToolApp(id: "figcraft", name: "FigCraft", bundleIDs: ["ai.storyteller.figcraft"], namePrefixes: ["FigCraft"],
                                  symbol: "square.on.square", tint: 0xFF8FB8)
    static let photoshop = ToolApp(id: "photoshop", name: "Photoshop", bundleIDs: ["com.adobe.Photoshop"],
                                   namePrefixes: ["Adobe Photoshop"], symbol: "photo", tint: 0x31A8FF)
    static let illustrator = ToolApp(id: "illustrator", name: "Illustrator", bundleIDs: ["com.adobe.illustrator"],
                                     namePrefixes: ["Adobe Illustrator"], symbol: "pencil.and.outline", onlyIfInstalled: true, tint: 0xFF9A00)
    static let sketch = ToolApp(id: "sketch", name: "Sketch", bundleIDs: ["com.bohemiancoding.sketch3"], namePrefixes: ["Sketch"],
                                symbol: "diamond", onlyIfInstalled: true, tint: 0xF7B500)
    static let design = [figma, figcraft, photoshop, illustrator, sketch]

    static let xcode = ToolApp(id: "xcode", name: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], namePrefixes: ["Xcode"],
                               symbol: "hammer", tint: 0x1E8CFF)
    static let androidStudio = ToolApp(id: "android-studio", name: "Android Studio", bundleIDs: ["com.google.android.studio"],
                                       namePrefixes: ["Android Studio"], symbol: "apps.iphone", tint: 0x3DDC84)
    static let vscode = ToolApp(id: "vscode", name: "VS Code", bundleIDs: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"],
                                namePrefixes: ["Visual Studio Code"], symbol: "chevron.left.forwardslash.chevron.right", tint: 0x23A9F2)
    static let terminal = ToolApp(id: "terminal", name: "Terminal", bundleIDs: ["com.apple.Terminal"], namePrefixes: ["Terminal"],
                                  symbol: "terminal", tint: 0x5B4A6B)
    static let github = ToolApp(id: "github", name: "GitHub", bundleIDs: ["com.github.GitHubClient"], namePrefixes: ["GitHub Desktop"],
                                symbol: "arrow.triangle.pull", web: URL(string: "https://github.com/pulls"), tint: 0x6E5494)
    static let dev = [xcode, androidStudio, vscode, terminal, github]

    static let metaAds = ToolApp(id: "meta-ads", name: "Meta Ads", symbol: "megaphone",
                                 web: URL(string: "https://adsmanager.facebook.com/"), tint: 0x0866FF)
    static let analytics = ToolApp(id: "analytics", name: "Analytics", symbol: "chart.bar.xaxis",
                                   web: URL(string: "https://analytics.google.com/"), tint: 0xF9AB00)
    static let instagram = ToolApp(id: "instagram", name: "Instagram", symbol: "camera",
                                   web: URL(string: "https://www.instagram.com/"), tint: 0xE1306C)
    static let tiktok = ToolApp(id: "tiktok", name: "TikTok", symbol: "music.note",
                                web: URL(string: "https://www.tiktok.com/tiktokstudio"), tint: 0x25F4EE)
    static let canva = ToolApp(id: "canva", name: "Canva", bundleIDs: ["com.canva.CanvaDesktop"], namePrefixes: ["Canva"],
                               symbol: "paintpalette", web: URL(string: "https://www.canva.com/"), tint: 0x00C4CC)
    static let marketing = [metaAds, analytics, instagram, tiktok, canva]
}

/// Alat + statusnya saat ini (dihitung ulang saat store disegarkan).
struct ToolEntry: Identifiable, Equatable {
    let app: ToolApp
    let status: ToolApp.Status
    var id: String { app.id }

    var subtitle: String {
        switch status {
        case .installed: return "Buka"
        case .web: return "Buka di web"
        case .missing: return "Belum terpasang"
        }
    }

    var available: Bool { status != .missing }

    static func resolve(_ apps: [ToolApp]) -> [ToolEntry] {
        apps.map { ToolEntry(app: $0, status: $0.status()) }.filter { !$0.app.onlyIfInstalled || $0.status != .missing }
    }

    /// Buka app; `files` (opsional) dibuka di app itu. Tanpa app: web, atau app bawaan untuk file.
    @MainActor
    func open(files: [URL] = []) {
        switch status {
        case .installed(let u):
            let cfg = NSWorkspace.OpenConfiguration()
            if files.isEmpty {
                NSWorkspace.shared.openApplication(at: u, configuration: cfg)
            } else {
                NSWorkspace.shared.open(files, withApplicationAt: u, configuration: cfg)
            }
        case .web(let w):
            if files.isEmpty || files.allSatisfy({ !$0.isFileURL }) {
                for f in files.isEmpty ? [w] : files { NSWorkspace.shared.open(f) }
            } else {
                files.forEach { NSWorkspace.shared.open($0) }
            }
        case .missing:
            files.forEach { NSWorkspace.shared.open($0) }
        }
        DebugLog.write("tool open \(app.id) files=\(files.count)")
    }
}

// MARK: - File terbaru (Spotlight)

struct RecentFile: Identifiable, Equatable {
    let url: URL
    let modified: Date
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

enum RecentFiles {
    /// Query mdfind untuk ekstensi (tanpa beda huruf besar-kecil).
    static func query(_ ext: String) -> String { "kMDItemFSName == \"*.\(ext)\"c" }

    /// Path hasil mdfind → file terbaru dulu; abaikan Library, Trash, dan file yang sudah tidak ada.
    static func parse(_ output: String, limit: Int, modDate: (String) -> Date? = { DataFile.modDate(URL(fileURLWithPath: $0)) }) -> [RecentFile] {
        let home = NSHomeDirectory()
        let skip = [home + "/Library/", home + "/.Trash/", "/.Trash/"]
        var seen = Set<String>()
        let files: [RecentFile] = output.split(separator: "\n").compactMap { l in
            let p = String(l).trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty, p.hasPrefix("/"), !skip.contains(where: { p.contains($0) }), seen.insert(p).inserted,
                  let d = modDate(p) else { return nil }
            return RecentFile(url: URL(fileURLWithPath: p), modified: d)
        }
        return Array(files.sorted { $0.modified > $1.modified }.prefix(limit))
    }

    private static func modDate(_ path: String) -> Date? { DataFile.modDate(URL(fileURLWithPath: path)) }

    /// Jalankan mdfind (folder rumah saja) dengan batas waktu; menunggu hasilnya (jangan di main thread kecuali uji).
    static func findSync(ext: String, limit: Int = 5, timeout: TimeInterval = 4) -> [RecentFile] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["-onlyin", NSHomeDirectory(), query(ext)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self), limit: limit, modDate: modDate)
    }

    /// `findSync` di luar main thread.
    static func find(ext: String, limit: Int = 5, timeout: TimeInterval = 4) async -> [RecentFile] {
        await Task.detached(priority: .utility) { findSync(ext: ext, limit: limit, timeout: timeout) }.value
    }

    static let relFmt: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.locale = Theme.idLocale; f.unitsStyle = .short; return f
    }()

    static func ago(_ d: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(d) < 60 ? "baru saja" : relFmt.localizedString(for: d, relativeTo: now)
    }
}

// MARK: - Tampilan bersama

/// Petak alat: ikon app (atau simbol) + nama + status. Tidak terpasang = redup, tidak bisa diklik.
struct ToolTile: View {
    @Environment(\.palette) private var p
    let entry: ToolEntry
    var compact = false
    let action: () -> Void
    @State private var hover = false

    private var icon: some View {
        Group {
            if case .installed(let u) = entry.status {
                Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().interpolation(.high)
            } else {
                Image(systemName: entry.app.symbol).font(.system(size: compact ? 11 : 13, weight: .bold))
                    .foregroundStyle(p.isComic ? Comic.ink : Color(hex: entry.app.tint))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if p.isComic {
                            Rectangle().fill(Color(hex: entry.app.tint).opacity(0.35))
                                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.2))
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: entry.app.tint).opacity(p.isAnime ? 0.28 : 0.18))
                        }
                    }
            }
        }
        .frame(width: compact ? 20 : 24, height: compact ? 20 : 24)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                icon
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.app.name).font(p.body(compact ? 11 : 11.5, bold: true)).foregroundStyle(p.text)
                    Text(entry.subtitle).font(p.body(9)).foregroundStyle(entry.available ? p.textSoft : p.textSoft.opacity(0.8))
                }
                .lineLimit(1).fixedSize()
            }
            .padding(.leading, 5).padding(.trailing, 9).padding(.vertical, 4)
            .background {
                if p.isComic {
                    Rectangle().fill(hover && entry.available ? Comic.yellow : .white)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.8))
                        .background(Rectangle().fill(Comic.ink).offset(x: 2, y: 2))
                } else {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(hover && entry.available ? p.accent.opacity(p.isAnime ? 0.3 : 0.18) : p.rowFill)
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color(hex: entry.app.tint).opacity(entry.available ? 0.45 : 0.15), lineWidth: 1))
                }
            }
            .opacity(entry.available ? 1 : 0.55)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!entry.available)
        .modifier(PointingIf(on: entry.available))
        .trackHover($hover)
        .help(entry.available ? "\(entry.subtitle) \(entry.app.name)" : "\(entry.app.name) belum terpasang di Mac ini")
    }
}

/// Judul bagian kecil di dalam widget alat.
struct ToolSection<Trailing: View>: View {
    @Environment(\.palette) private var p
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(p.isComic ? title.uppercased() : title)
                .font(p.isComic ? Comic.title(12) : Theme.font(10.5, .bold))
                .foregroundStyle(p.isComic ? Comic.ink : p.inkSoft)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
    }
}

extension ToolSection where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// Baris file / tautan: ikon + nama + keterangan; klik = buka.
struct ToolFileRow: View {
    @Environment(\.palette) private var p
    let icon: NSImage?
    var symbol = "doc"
    let title: String
    let detail: String
    var help = ""
    let action: () -> Void
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 7) {
                    Group {
                        if let icon {
                            Image(nsImage: icon).resizable().interpolation(.high)
                        } else {
                            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(p.isComic ? Comic.ink : p.accent)
                        }
                    }
                    .frame(width: 18, height: 18)
                    Text(title).font(p.body(11.5, bold: true)).foregroundStyle(p.text).lineLimit(1).truncationMode(.middle)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(detail).font(p.body(9.5)).foregroundStyle(p.textSoft).lineLimit(1).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help(help)
            if let onRemove {
                KitIconButton(system: "xmark", help: "Hapus", size: 16, action: onRemove).opacity(0.6)
            }
        }
        .kitRow()
    }
}
